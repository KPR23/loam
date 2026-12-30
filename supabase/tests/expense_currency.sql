-- TAP-compatible, rollback-only integration tests. Use supabase test db.
-- A splits an expense with B in a currency other than PLN and later corrects the currency.
begin;
set local plpgsql.check_asserts=on;
select '1..5' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true),
 set_config('test.e',gen_random_uuid()::text,true),set_config('test.p',gen_random_uuid()::text,true),
 set_config('test.rule',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'currency-a@example.invalid'),
 (current_setting('test.b')::uuid,'currency-b@example.invalid');
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
 values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),current_setting('test.a')::uuid,now());

create function pg_temp.dinner(p_currency text) returns jsonb language sql as $$
  select jsonb_build_object('id',current_setting('test.e'),'amount_minor',10000,'currency',p_currency,'category','dining',
    'title','Dinner','spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
      jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',4000),
      jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',6000)))
$$;
create function pg_temp.sign_in(p_user text) returns void language sql as $$
  select set_config('request.jwt.claim.sub',current_setting(p_user),true)
$$;
create function pg_temp.version() returns bigint language sql as $$
  select version from public.expense where id=current_setting('test.e')::uuid
$$;
-- What A sees between them, such as 'USD 6000'.
create function pg_temp.balances() returns text language sql as $$
  select coalesce(string_agg(currency||' '||amount_minor,', ' order by currency),'') from public.balance_snapshot()
$$;

set local role authenticated;
select pg_temp.sign_in('test.a');
select public.save_expense(pg_temp.dinner('PLN'));
select pg_temp.sign_in('test.b');
select public.respond_to_expense_share(current_setting('test.e')::uuid,'accept');
select pg_temp.sign_in('test.a');
do $$ begin assert pg_temp.balances()='PLN 6000','Accepted share missing from the balance'; end $$;

select public.save_expense(pg_temp.dinner('USD'),pg_temp.version());
do $$ begin
 assert (select status='pending' from public.expense_share where expense_id=current_setting('test.e')::uuid and user_id=current_setting('test.b')::uuid),
  'The same number in another currency kept the old answer';
 assert pg_temp.balances()='','An unanswered currency still counts';
 assert exists(select 1 from public.activity_event where expense_id=current_setting('test.e')::uuid and kind='edited'
  and changes @> '[{"field":"amount","from_currency":"PLN","to_currency":"USD"}]'),'History does not say the currency changed';
end $$;
select 'ok 1 - changing only the currency asks for an answer again and is in the history' as result;

select pg_temp.sign_in('test.b');
select public.respond_to_expense_share(current_setting('test.e')::uuid,'accept');
select pg_temp.sign_in('test.a');
select public.save_expense(pg_temp.dinner('USD'),pg_temp.version());
do $$ begin
 assert pg_temp.balances()='USD 6000','The balance is not in the currency of the expense';
end $$;
select 'ok 2 - the balance is in the currency of the expense and an unchanged edit keeps the answer' as result;

select pg_temp.sign_in('test.b');
do $$ declare denied boolean:=false; begin
 begin perform public.create_repayment(current_setting('test.a')::uuid,1000,'PLN',null,current_date,gen_random_uuid());
 exception when raise_exception then denied:=true; end;
 assert denied,'A dollar debt was repaid in PLN';
 perform public.create_repayment(current_setting('test.a')::uuid,2000,'USD',null,current_date,gen_random_uuid());
end $$;
select pg_temp.sign_in('test.a');
do $$ begin assert pg_temp.balances()='USD 4000','A partial repayment in dollars was not counted'; end $$;
select 'ok 3 - a debt is repaid in its own currency' as result;

-- Correcting the currency after a repayment: the repayment stays what was really paid.
select public.save_expense(pg_temp.dinner('EUR'),pg_temp.version());
select pg_temp.sign_in('test.b');
select public.respond_to_expense_share(current_setting('test.e')::uuid,'accept');
select pg_temp.sign_in('test.a');
do $$ begin assert pg_temp.balances()='EUR 6000, USD -2000','A recorded repayment changed its currency'; end $$;
select 'ok 4 - a recorded repayment keeps its currency when the expense changes' as result;

select public.save_recurring_rule(jsonb_build_object('id',current_setting('test.rule'),'amount_minor',1000,'currency','USD','category','entertainment',
 'title','Subscription','paid_by',current_setting('test.a'),'shares',jsonb_build_array(jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',1000)),
 'interval_count',1,'interval_unit','month','start_date',current_date,'next_occurrence',current_date));
do $$ begin
 assert public.materialize_recurring_rules(current_date)=1,'The due occurrence was not created';
 assert (select currency='USD' and amount_minor=1000 from public.expense where recurring_id=current_setting('test.rule')::uuid),'An occurrence lost the currency of its rule';
end $$;
select 'ok 5 - a repeating expense keeps its currency' as result;

rollback;
