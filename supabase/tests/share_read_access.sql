-- TAP-compatible, rollback-only integration tests. Use supabase test db.
-- Guards who can read expense shares: an active account sees every share of the
-- expenses it created or takes part in, and nothing else.
begin;
set local plpgsql.check_asserts=on;
select '1..4' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true),
  set_config('test.c',gen_random_uuid()::text,true),set_config('test.o',gen_random_uuid()::text,true),
  set_config('test.e1',gen_random_uuid()::text,true),set_config('test.e2',gen_random_uuid()::text,true),
  set_config('test.e3',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'share-a@example.invalid'),
  (current_setting('test.b')::uuid,'share-b@example.invalid'),(current_setting('test.c')::uuid,'share-c@example.invalid'),
  (current_setting('test.o')::uuid,'share-outsider@example.invalid');
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
  select least(current_setting('test.a')::uuid,f),greatest(current_setting('test.a')::uuid,f),current_setting('test.a')::uuid,now()
  from unnest(array[current_setting('test.b')::uuid,current_setting('test.c')::uuid]) f;
-- Adding people without an account needs Pro.
select public.record_pro_entitlement(current_setting('test.a')::uuid,true,null);

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select set_config('test.p',(select user_id::text from public.create_placeholder_friend('Zosia')),true);
-- e1: A+B, later refunded. e2: A+B+C, left pending. e3: A+placeholder.
select public.save_expense(jsonb_build_object('id',v.id,'amount_minor',100*cardinality(v.people),'currency','PLN','category','dining',
  'title','Dinner','spent_at',current_date,'paid_by',current_setting('test.a'),
  'shares',(select jsonb_agg(jsonb_build_object('user_id',u,'amount_minor',100)) from unnest(v.people) u)))
from (values
  (current_setting('test.e1'),array[current_setting('test.a'),current_setting('test.b')]),
  (current_setting('test.e2'),array[current_setting('test.a'),current_setting('test.b'),current_setting('test.c')]),
  (current_setting('test.e3'),array[current_setting('test.a'),current_setting('test.p')])
) v(id,people);
select public.mark_expense_refunded(current_setting('test.e1')::uuid,true,
  (select version from public.expense where id=current_setting('test.e1')::uuid));
-- Declines C's pending share and drops the connection.
select public.remove_connection(current_setting('test.c')::uuid);
reset role;

-- Compares what the caller sees with the access rule, computed without RLS.
create function pg_temp.visible() returns text[] language sql security invoker as $$
  select coalesce(array_agg(expense_id||':'||user_id order by expense_id,user_id),'{}') from public.expense_share
$$;
create function pg_temp.entitled(p uuid) returns text[] language sql security definer as $$
  select coalesce(array_agg(s.expense_id||':'||s.user_id order by s.expense_id,s.user_id),'{}')
  from public.expense_share s join public.expense e on e.id=s.expense_id
  where exists(select 1 from public.profile where id=p and deleted_at is null)
    and (e.created_by=p or exists(select 1 from public.expense_share m where m.expense_id=s.expense_id and m.user_id=p))
$$;
create function pg_temp.check_reader(p_user text, p_rows int) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub',p_user,true);
  assert pg_temp.visible()=pg_temp.entitled(nullif(p_user,'')::uuid),'Visible shares differ from the access rule';
  assert cardinality(pg_temp.visible())=p_rows,format('Expected %s shares, saw %s',p_rows,cardinality(pg_temp.visible()));
end $$;

set local role authenticated;
select pg_temp.check_reader(current_setting('test.a'),7);
select pg_temp.check_reader(current_setting('test.b'),5);
select pg_temp.check_reader(current_setting('test.c'),3);
select pg_temp.check_reader(current_setting('test.p'),2);
select 'ok 1 - participants see all shares, including refunded, declined and placeholder ones' as result;

select pg_temp.check_reader(current_setting('test.o'),0);
select pg_temp.check_reader('',0);
select 'ok 2 - outsiders and callers without an account see nothing' as result;

-- A creator keeps access even without a share of their own.
reset role;
delete from public.expense_share where expense_id=current_setting('test.e3')::uuid and user_id=current_setting('test.a')::uuid;
set local role authenticated;
select pg_temp.check_reader(current_setting('test.a'),6);
select 'ok 3 - the creator reads shares of an expense they have no share in' as result;

reset role;
update public.profile set deleted_at=now() where id=current_setting('test.b')::uuid;
set local role authenticated;
select pg_temp.check_reader(current_setting('test.b'),0);
select 'ok 4 - a deleted account loses access to its own shares too' as result;
rollback;
