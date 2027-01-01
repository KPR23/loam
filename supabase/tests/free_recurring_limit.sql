-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..4' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.one',gen_random_uuid()::text,true),
 set_config('test.two',gen_random_uuid()::text,true),set_config('test.three',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'limit-a@example.invalid');
create function pg_temp.save(p_id text,p_version bigint default null,p_active boolean default true) returns uuid language sql as $$
  select public.save_recurring_rule(jsonb_build_object('id',current_setting(p_id),'amount_minor',1000,'currency','PLN','category','housing','title','Rent',
    'paid_by',current_setting('test.a'),'shares',jsonb_build_array(jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',1000)),
    'interval_unit','month','interval_count',1,'start_date',current_date,'next_occurrence',current_date+30,'is_active',p_active),p_version)
$$;
create function pg_temp.refused(p_id text) returns boolean language plpgsql as $$
begin
  perform pg_temp.save(p_id);
  return false;
exception when raise_exception then
  assert sqlerrm='The free plan includes 2 repeating expenses.','Unexpected error: '||sqlerrm;
  return true;
end $$;

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select pg_temp.save('test.one'),pg_temp.save('test.two');
do $$ begin
 assert pg_temp.refused('test.three'),'A free account started a third rule';
 -- Editing a rule at the limit upserts it, which must not count as a new one.
 perform pg_temp.save('test.two',1);
end $$;
select 'ok 1 - Free includes two repeating expenses, which stay editable' as result;

select pg_temp.save('test.one',1,false);
do $$ begin assert not pg_temp.refused('test.three'),'A stopped rule kept its place'; end $$;
select 'ok 2 - stopping one makes room' as result;

reset role;
update public.recurring_rule set end_date=current_date,next_occurrence=current_date+30 where id=current_setting('test.two')::uuid;
set local role authenticated;
do $$ begin
 perform pg_temp.save('test.one',2);
 -- Saving the ended rule again would give it new dates, and a third place.
 begin
  perform pg_temp.save('test.two',2);
  assert false,'An ended rule restarted over the limit';
 exception when raise_exception then
  assert sqlerrm='The free plan includes 2 repeating expenses.','Unexpected error: '||sqlerrm;
 end;
end $$;
select 'ok 3 - an ended rule cannot restart over the limit' as result;

reset role;
select public.record_pro_entitlement(current_setting('test.a')::uuid,true,null);
set local role authenticated;
select pg_temp.save('test.two',2);
do $$ begin
 assert (select count(*)=3 from public.recurring_rule where owner_user_id=current_setting('test.a')::uuid and is_active),'Pro was limited';
end $$;
select 'ok 4 - Pro has no limit' as result;
rollback;
