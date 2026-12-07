-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..4' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'scan-a@example.invalid'),
 (current_setting('test.b')::uuid,'scan-b@example.invalid');

do $$ declare r text; p text; begin
 foreach r in array array['anon','authenticated'] loop
   assert not has_function_privilege(r,'public.take_receipt_scan_quota(uuid)','EXECUTE'),r||' can take scan quota';
   foreach p in array array['SELECT','INSERT','UPDATE','DELETE'] loop
     assert not has_table_privilege(r,'public.receipt_scan_usage',p),format('%s has %s on scan usage',r,p);
   end loop;
 end loop;
 assert has_function_privilege('service_role','public.take_receipt_scan_quota(uuid)','EXECUTE'),'The function cannot take quota';
 assert (select relrowsecurity from pg_class where oid='public.receipt_scan_usage'::regclass),'RLS is off';
end $$;
select 'ok 1 - only the server can count scans' as result;

set local role service_role;
do $$ declare a uuid:=current_setting('test.a')::uuid; i integer; begin
 for i in 1..30 loop
   assert public.take_receipt_scan_quota(a),'Refused within the limit at '||i;
 end loop;
 assert not public.take_receipt_scan_quota(a),'Allowed over the limit';
 assert not public.take_receipt_scan_quota(a),'Allowed over the limit twice';
 assert public.take_receipt_scan_quota(current_setting('test.b')::uuid),'One account used up another''s limit';
end $$;
reset role;
select 'ok 2 - thirty scans a day for each account' as result;

update public.receipt_scan_usage set day=day-1 where user_id=current_setting('test.a')::uuid;
do $$ declare a uuid:=current_setting('test.a')::uuid; begin
 assert public.take_receipt_scan_quota(a),'The limit did not reset on a new day';
 assert (select count(*)=1 and max(count)=1 from public.receipt_scan_usage where user_id=a),'Earlier days kept';
end $$;
select 'ok 3 - the count starts over the next day' as result;

update auth.users set deleted_at=now() where id=current_setting('test.a')::uuid;
do $$ begin
 assert not exists(select 1 from public.receipt_scan_usage where user_id=current_setting('test.a')::uuid),'A deleted account kept its count';
 assert exists(select 1 from public.receipt_scan_usage where user_id=current_setting('test.b')::uuid),'Another account lost its count';
end $$;
select 'ok 4 - deleting the account removes its count' as result;
rollback;
