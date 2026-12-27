-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..8' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true),
  set_config('test.c',gen_random_uuid()::text,true),
  set_config('test.e',gen_random_uuid()::text,true),set_config('test.e2',gen_random_uuid()::text,true),
  set_config('test.e3',gen_random_uuid()::text,true),
  set_config('test.e4',gen_random_uuid()::text,true),set_config('test.e5',gen_random_uuid()::text,true),
  set_config('test.e6',gen_random_uuid()::text,true);
insert into auth.users(id,email) select current_setting('test.'||k)::uuid,'removed-'||k||'@example.invalid' from unnest(array['a','b','c']) k;
-- b and c are a's friends.
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
select least(x,y),greatest(x,y),x,now() from (values
  (current_setting('test.a')::uuid,current_setting('test.b')::uuid),(current_setting('test.a')::uuid,current_setting('test.c')::uuid)) v(x,y);
select public.record_pro_entitlement(current_setting('test.a')::uuid,true,null);

create function pg_temp.payload(p_id text,p_title text,p_paid_by text,p_shares jsonb) returns jsonb language sql as $$
  select jsonb_build_object('id',current_setting('test.'||p_id),'currency','PLN','category','dining','title',p_title,'spent_at',current_date,
    'paid_by',current_setting('test.'||p_paid_by),'amount_minor',(select sum(value::integer) from jsonb_each_text(p_shares)),
    'shares',(select jsonb_agg(jsonb_build_object('user_id',current_setting('test.'||key),'amount_minor',value::integer)) from jsonb_each_text(p_shares)))
$$;
create function pg_temp.version(p_id text) returns bigint language sql as $$ select version from public.expense where id=current_setting('test.'||p_id)::uuid $$;

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select set_config('test.p',(select user_id::text from public.create_placeholder_friend('Zosia')),true);
select public.save_expense(pg_temp.payload('e','Dinner','a','{"a":300,"b":300,"p":300}'));
select public.save_expense(pg_temp.payload('e2','Taxi','a','{"a":200,"c":200}'));
select public.save_expense(pg_temp.payload('e4','Tickets','c','{"a":300,"c":300}'));
select set_config('request.jwt.claim.sub',current_setting('test.c'),true);
select public.respond_to_expense_share(current_setting('test.e4')::uuid,'accept');
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.create_repayment(current_setting('test.c')::uuid,300,'PLN',null,current_date,gen_random_uuid());
select public.remove_connection(current_setting('test.p')::uuid);
select public.remove_connection(current_setting('test.c')::uuid);

select public.save_expense(pg_temp.payload('e','Supper','a','{"a":300,"b":300,"p":300}'),pg_temp.version('e'));
select public.save_expense(pg_temp.payload('e2','Cab','a','{"a":200,"c":200}'),pg_temp.version('e2'));
do $$ begin
 assert (select title from public.expense where id=current_setting('test.e')::uuid)='Supper','Title not saved';
 assert (select status from public.expense_share where expense_id=current_setting('test.e2')::uuid and user_id=current_setting('test.c')::uuid)='rejected','A title edit reopened a removed friend''s answer';
end $$;
select 'ok 1 - an expense with removed people can be edited' as result;

do $$ begin
 perform public.save_expense(pg_temp.payload('e2','Cab','a','{"a":200,"c":500}'),pg_temp.version('e2'));
 assert false,'A removed friend was charged more';
exception when raise_exception then assert sqlerrm='Every participant must be connected to the creator',sqlerrm; end $$;
do $$ begin
 perform public.save_expense(pg_temp.payload('e2','Cab','c','{"a":200,"c":200}'),pg_temp.version('e2'));
 assert false,'A removed friend became the payer';
exception when raise_exception then assert sqlerrm='Every participant must be connected to the creator',sqlerrm; end $$;
do $$ begin
 perform public.save_expense(pg_temp.payload('e2','Cab','a','{"a":200,"c":200,"p":200}'),pg_temp.version('e2'));
 assert false,'A removed person was added to an expense';
exception when raise_exception then assert sqlerrm='Participant unavailable',sqlerrm; end $$;
select 'ok 2 - a removed friend can''t be charged more and nobody removed can be added' as result;

-- A changed amount for a removed person without an account doesn't wait for an answer or show as a balance.
select public.save_expense(pg_temp.payload('e','Supper','a','{"a":400,"b":400,"p":400}'),pg_temp.version('e'));
do $$ begin
 assert (select status from public.expense_share where expense_id=current_setting('test.e')::uuid and user_id=current_setting('test.p')::uuid)='accepted','Their share waits for an answer nobody can give';
 assert not exists(select 1 from public.balance_snapshot() where person_id=current_setting('test.p')::uuid),'An edit brought back a settled balance';
end $$;
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.create_expense_edit_proposal(current_setting('test.e')::uuid,pg_temp.version('e'),pg_temp.payload('e','Late supper','a','{"a":400,"b":400,"p":400}'));
select 'ok 3 - amounts can change and a participant can suggest changes' as result;

select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
delete from public.expense where id=current_setting('test.e')::uuid;
do $$ begin
 assert not exists(select 1 from public.balance_snapshot() where person_id=current_setting('test.p')::uuid),'Deleting an old expense brought back a settled balance';
end $$;
select 'ok 4 - deleting an expense doesn''t bring back a removed person''s balance' as result;

-- b suggests a title while their share waits, then removes a, which declines the share.
select public.save_expense(pg_temp.payload('e3','Lunch','a','{"a":250,"b":250}'));
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select set_config('test.proposal',public.create_expense_edit_proposal(current_setting('test.e3')::uuid,pg_temp.version('e3'),pg_temp.payload('e3','Brunch','a','{"a":250,"b":250}'))::text,true);
select public.remove_connection(current_setting('test.a')::uuid);
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.respond_to_edit_proposal(current_setting('test.proposal')::uuid,true);
do $$ begin
 assert (select title from public.expense where id=current_setting('test.e3')::uuid)='Brunch','Suggestion not applied';
 assert (select status from public.expense_share where expense_id=current_setting('test.e3')::uuid and user_id=current_setting('test.b')::uuid)='rejected','Accepting an old suggestion charged someone who had left';
end $$;
select 'ok 5 - accepting an old suggestion keeps the answer of someone no longer connected' as result;

-- c paid for e4 and was settled up. Lowering a's share would leave c owing the difference.
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin
 perform public.save_expense(pg_temp.payload('e4','Tickets','c','{"a":1,"c":300}'),pg_temp.version('e4'));
 assert false,'What a removed payer is owed was changed';
exception when raise_exception then assert sqlerrm='Every participant must be connected to the creator',sqlerrm; end $$;
select public.save_expense(pg_temp.payload('e4','Concert tickets','c','{"a":300,"c":300}'),pg_temp.version('e4'));
do $$ begin
 assert not exists(select 1 from public.balance_snapshot() where person_id=current_setting('test.c')::uuid),'A title edit moved a settled balance';
end $$;
select 'ok 6 - what a removed payer is owed can''t change' as result;
-- a repaid c's e4 before removing them, so deleting it must not leave c owing the 300.
delete from public.expense where id=current_setting('test.e4')::uuid;
do $$ begin
 assert not exists(select 1 from public.expense where id=current_setting('test.e4')::uuid),'Not deleted';
 assert not exists(select 1 from public.balance_snapshot()),'Deleting an old expense brought back a removed friend''s balance';
end $$;
select set_config('request.jwt.claim.sub',current_setting('test.c'),true);
do $$ begin
 assert not exists(select 1 from public.balance_snapshot()),'The removed friend got a balance';
 assert (select count(*) from public.activity_page() where kind like '%repayment%')=1,'The removed friend was told about a repayment nobody made';
end $$;
select 'ok 7 - deleting an expense keeps a removed friend settled, for both and quietly' as result;

-- b, a friend again, repaid e5 and is owed it back once it is deleted. e6 stays open when the
-- connection goes, as it can when an account is closed, and its debt disappears with it.
reset role;
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),
  current_setting('test.a')::uuid,now());
set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.save_expense(pg_temp.payload('e5','Museum','a','{"a":500,"b":500}'));
select public.save_expense(pg_temp.payload('e6','Boat','a','{"a":700,"b":700}'));
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.respond_to_expense_share(current_setting('test.e5')::uuid,'accept');
select public.create_repayment(current_setting('test.a')::uuid,500,'PLN',null,current_date,gen_random_uuid());
select public.respond_to_expense_share(current_setting('test.e6')::uuid,'accept');
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
savepoint connected;
delete from public.expense where id=current_setting('test.e5')::uuid;
do $$ begin assert (select amount_minor from public.balance_snapshot())=200,'A friend lost what they repaid for a deleted expense'; end $$;
rollback to connected;
reset role;
delete from public.user_connection where current_setting('test.b')::uuid in (user_a,user_b);
set local role authenticated;
delete from public.expense where id=current_setting('test.e6')::uuid;
do $$ begin assert not exists(select 1 from public.balance_snapshot()),'An open debt outlived its expense'; end $$;
delete from public.expense where id=current_setting('test.e5')::uuid;
do $$ begin assert not exists(select 1 from public.balance_snapshot()),'A settled expense left a balance'; end $$;
reset role;
select 'ok 8 - friends keep a difference and open debts go with their expense' as result;
rollback;
