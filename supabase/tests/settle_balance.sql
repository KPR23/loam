-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..8' as plan;
select set_config('test.'||k,gen_random_uuid()::text,true) from unnest(array['a','b','op1','op2','op3']) k;
insert into auth.users(id,email) select current_setting('test.'||k)::uuid,'settle-'||k||'@example.invalid' from unnest(array['a','b']) k;
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),
  current_setting('test.a')::uuid,now());

-- p_payer pays p_amount in full for the other one, who accepts.
create function pg_temp.lend(p_payer text,p_amount integer,p_currency text) returns void language plpgsql as $$
declare v_id uuid:=gen_random_uuid(); v_other text:=case p_payer when 'a' then 'b' else 'a' end;
begin
  perform set_config('request.jwt.claim.sub',current_setting('test.'||p_payer),true);
  perform public.save_expense(jsonb_build_object('id',v_id,'amount_minor',p_amount,'currency',p_currency,'category','dining','title','Loan',
    'spent_at',current_date,'paid_by',current_setting('test.'||p_payer),'shares',jsonb_build_array(
      jsonb_build_object('user_id',current_setting('test.'||p_payer),'amount_minor',0),
      jsonb_build_object('user_id',current_setting('test.'||v_other),'amount_minor',p_amount))));
  perform set_config('request.jwt.claim.sub',current_setting('test.'||v_other),true);
  perform public.respond_to_expense_share(v_id,'accept');
end $$;
create function pg_temp.as_user(p_who text) returns void language sql as $$
  select set_config('request.jwt.claim.sub',current_setting('test.'||p_who),true)
$$;
create function pg_temp.balances() returns text language sql as $$
  select string_agg(currency||' '||amount_minor,', ' order by currency) from public.balance_snapshot()
$$;
create function pg_temp.settle(p_other text,p_received boolean,p_amount integer,p_currency text,p_net integer,p_balances jsonb,p_operation uuid default gen_random_uuid())
returns uuid language sql as $$
  select public.settle_balance(current_setting('test.'||p_other)::uuid,p_received,p_amount,p_currency,p_net,
    (select coalesce(jsonb_agg(jsonb_build_object('currency',key,'amount_minor',value)),'[]') from jsonb_each(p_balances)),'Transfer',current_date,p_operation)
$$;
create function pg_temp.fails(p_sql text,p_error text) returns boolean language plpgsql as $$
begin
  execute p_sql;
  return false;
exception when raise_exception then
  if sqlerrm like p_error||'%' then return true; end if;
  raise;
end $$;

set local role authenticated;
-- a owes b 100 EUR and b owes a 50 PLN, which the app shows as 393.50 PLN.
select pg_temp.lend('b',10000,'EUR'),pg_temp.lend('a',5000,'PLN');
select pg_temp.as_user('a');
do $$ begin
  assert pg_temp.balances()='EUR -10000, PLN 5000','Unexpected starting point: '||pg_temp.balances();
  perform pg_temp.settle('b',false,39400,'PLN',-39350,'{"EUR":-10000,"PLN":5000}',current_setting('test.op1')::uuid);
  assert pg_temp.balances()='PLN 50','Rounding up did not leave 0.50 PLN owed back: '||coalesce(pg_temp.balances(),'none');
  perform pg_temp.settle('b',false,39400,'PLN',-39350,'{"EUR":-10000,"PLN":5000}',current_setting('test.op1')::uuid);
  assert pg_temp.balances()='PLN 50','A retry settled again';
end $$;
select 'ok 1 - one payment closes both currencies and the rest is owed the other way' as result;

do $$ begin
  assert (select array_agg(amount_minor||' '||currency||' '||title) from public.balance_history(current_setting('test.b')::uuid) where kind='repayment')
    =array['39400 PLN Transfer'],'The payer''s history does not show the payment once';
  assert (select array_agg(kind||' '||affected_share_minor||' '||currency) from public.activity_page() where kind like 'repayment%')
    =array['repayment_recorded 39400 PLN'],'Activity does not show the payment once';
  perform pg_temp.as_user('b');
  assert pg_temp.balances()='PLN -50','The two sides disagree';
  assert (select array_agg(amount_minor||' '||currency) from public.balance_history(current_setting('test.a')::uuid) where kind='repayment')
    =array['-39400 PLN'],'The receiver''s history does not show the payment once';
end $$;
select 'ok 2 - history and activity show one payment, as it was made' as result;

-- b pays the 0.50 back, then the same kind of debt is settled from the receiver's side, short.
do $$ begin
  perform pg_temp.settle('a',false,50,'PLN',-50,'{"PLN":-50}');
  assert pg_temp.balances() is null,'Not settled up';
  perform pg_temp.lend('b',10000,'EUR'); perform pg_temp.lend('a',5000,'PLN');
  perform pg_temp.as_user('b');
  perform pg_temp.settle('a',true,8000,'EUR',8873,'{"EUR":10000,"PLN":-5000}',current_setting('test.op2')::uuid);
  assert pg_temp.balances()='EUR 984, PLN -492','A short payment did not lower both debts by its share: '||coalesce(pg_temp.balances(),'none');
  perform pg_temp.settle('a',true,873,'EUR',873,'{"EUR":984,"PLN":-492}');
  assert pg_temp.balances() is null,'Not settled up';
end $$;
select 'ok 3 - the receiver can record it, in either currency, and a short payment leaves its share of each' as result;

-- Paid in a currency neither debt is in.
do $$ begin
  perform pg_temp.lend('b',10000,'EUR'); perform pg_temp.lend('a',5000,'PLN');
  perform pg_temp.as_user('a');
  perform pg_temp.settle('b',false,10400,'USD',-10400,'{"EUR":-10000,"PLN":5000}');
  assert pg_temp.balances() is null,'A third currency did not settle both: '||pg_temp.balances();
  assert (select amount_minor||' '||currency from public.balance_history(current_setting('test.b')::uuid) where kind='repayment' and currency='USD')='10400 USD',
    'A payment in a third currency is not in history';
end $$;
select 'ok 4 - a third currency settles both' as result;

do $$ begin
  perform pg_temp.lend('b',10000,'EUR'); perform pg_temp.lend('a',5000,'PLN');
  perform pg_temp.as_user('a');
  assert pg_temp.fails($q$select pg_temp.settle('b',false,39350,'PLN',-39350,'{"EUR":-10000}')$q$,'Balance changed'),'Settled without a balance it did not know of';
  assert pg_temp.fails($q$select pg_temp.settle('b',false,39350,'PLN',-39350,'{"EUR":-9000,"PLN":5000}')$q$,'Balance changed'),'Settled an outdated balance';
  assert pg_temp.fails($q$select pg_temp.settle('b',true,39350,'PLN',-39350,'{"EUR":-10000,"PLN":5000}')$q$,'Invalid repayment'),'Settled the wrong way';
  assert pg_temp.fails($q$select pg_temp.settle('b',false,394000,'PLN',-39350,'{"EUR":-10000,"PLN":5000}')$q$,'Repayment far exceeds'),'Took ten times the debt';
  assert pg_temp.fails($q$select pg_temp.settle('b',false,39350000,'PLN',-39350000,'{"EUR":-10000,"PLN":5000}')$q$,'Invalid repayment'),'Took a made-up total';
  assert pg_temp.fails($q$select pg_temp.settle('b',false,1,'PLN',-1,'{"EUR":-10000,"PLN":5000}')$q$,'Invalid repayment'),'0.01 PLN wiped out both debts';
  assert pg_temp.balances()='EUR -10000, PLN 5000','A refused settlement changed a balance';
end $$;
select 'ok 5 - outdated, reversed and absurd settlements are refused' as result;

-- Both sides record the same payment: the second one sees the balance has changed.
do $$ begin
  perform pg_temp.settle('b',false,39400,'PLN',-39350,'{"EUR":-10000,"PLN":5000}');
  perform pg_temp.as_user('b');
  assert pg_temp.fails($q$select pg_temp.settle('a',true,39400,'PLN',39350,'{"EUR":10000,"PLN":-5000}')$q$,'Balance changed'),'The same payment counted twice';
  assert pg_temp.fails($q$select pg_temp.settle('a',true,100,'PLN',100,'{}')$q$,'Balance changed'),'Settled with nothing known';
end $$;
select 'ok 6 - a payment both sides record counts once' as result;

-- b owes a 100 EUR and 0.50 PLN. A skewed rate can make a payment count for less, never raise a debt.
do $$ begin
  perform pg_temp.lend('a',10000,'EUR'); perform pg_temp.as_user('a');
  assert pg_temp.balances()='EUR 10000, PLN 50','Unexpected starting point: '||pg_temp.balances();
  assert pg_temp.fails($q$select pg_temp.settle('b',true,1,'PLN',55000,'{"EUR":10000,"PLN":50}')$q$,'Invalid repayment'),'Recorded a payment that changes nothing';
  perform pg_temp.settle('b',true,1000,'PLN',55000,'{"EUR":10000,"PLN":50}');
  assert pg_temp.balances()='EUR 9818, PLN 49','A skewed rate raised a debt: '||pg_temp.balances();
end $$;
select 'ok 7 - a skewed rate never raises a debt' as result;

-- A share too small to change one of the debts still shows what was paid.
do $$ begin
  perform pg_temp.settle('b',true,42271,'PLN',42271,'{"EUR":9818,"PLN":49}');
  perform pg_temp.lend('a',992,'PLN'); perform pg_temp.lend('a',1,'EUR'); perform pg_temp.as_user('a');
  perform pg_temp.settle('b',true,400,'PLN',996,'{"EUR":1,"PLN":992}');
  assert pg_temp.balances()='EUR 1, PLN 594','Unexpected balances: '||pg_temp.balances();
  assert exists(select 1 from public.balance_history(current_setting('test.b')::uuid) where kind='repayment' and amount_minor=-400 and currency='PLN'),
    'History shows the change to the debt instead of the payment';
end $$;
select 'ok 8 - history shows the payment even when one debt does not change' as result;
rollback;
