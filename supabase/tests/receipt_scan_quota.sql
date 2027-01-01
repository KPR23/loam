-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..5' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'scan-a@example.invalid'),
 (current_setting('test.b')::uuid,'scan-b@example.invalid');

do $$ declare r text; p text; t text; f text; begin
 foreach r in array array['anon','authenticated'] loop
   foreach f in array array['public.take_receipt_scan_quota(uuid,uuid)','public.finish_receipt_scan(uuid,uuid,date,boolean,boolean)'] loop
     assert not has_function_privilege(r,f,'EXECUTE'),format('%s can run %s',r,f);
   end loop;
   foreach t in array array['public.receipt_scan','public.receipt_scan_usage'] loop
     foreach p in array array['SELECT','INSERT','UPDATE','DELETE'] loop
       assert not has_table_privilege(r,t,p),format('%s has %s on %s',r,p,t);
     end loop;
   end loop;
 end loop;
 assert (select bool_and(relrowsecurity) from pg_class where oid in ('public.receipt_scan'::regclass,'public.receipt_scan_usage'::regclass)),'RLS is off';
end $$;
select 'ok 1 - only the server can count scans' as result;

-- One photo, from asking to the model's answer.
create function pg_temp.scan(p_user text,p_scan uuid,p_read boolean default true) returns boolean language plpgsql as $$
declare v_day date;
begin
  v_day:=public.take_receipt_scan_quota(current_setting(p_user)::uuid,p_scan);
  if v_day is null then return false; end if;
  perform public.finish_receipt_scan(current_setting(p_user)::uuid,p_scan,v_day,true,p_read);
  return true;
end $$;

set local role service_role;
do $$ declare s uuid:=gen_random_uuid(); i integer; begin
 for i in 1..5 loop assert pg_temp.scan('test.a',s),'Refused photo '||i||' of one expense'; end loop;
 assert pg_temp.scan('test.a',gen_random_uuid()) and pg_temp.scan('test.a',gen_random_uuid()),'Several photos used several places';
 assert not pg_temp.scan('test.a',gen_random_uuid()),'Allowed a fourth expense on Free';
 assert pg_temp.scan('test.b',gen_random_uuid()),'One account used up another''s limit';
end $$;
select 'ok 2 - three expenses a month on Free, however many photos' as result;

do $$ declare i integer; begin
 -- b has used one place; scans that read nothing leave the other two free, up to ten photos a day.
 for i in 1..9 loop assert pg_temp.scan('test.b',gen_random_uuid(),false),'A scan that read nothing used a place at '||i; end loop;
 assert not pg_temp.scan('test.b',gen_random_uuid()),'Photos have no daily bound';
end $$;
select 'ok 3 - only a scan that read something counts, within a daily bound on photos' as result;

reset role;
select public.record_pro_entitlement(current_setting('test.a')::uuid,true,null);
do $$ declare s uuid:=gen_random_uuid(); i integer; begin
 for i in 1..10 loop assert pg_temp.scan('test.a',s),'Refused photo '||i||' of one expense'; end loop;
 assert pg_temp.scan('test.a',gen_random_uuid()),'Pro did not raise the limit';
 assert not pg_temp.scan('test.a',gen_random_uuid()),'Allowed a sixth expense in a day on Pro';
 assert not pg_temp.scan('test.a',s),'Allowed an eleventh photo of one expense';
end $$;
update public.receipt_scan set day=(date_trunc('month',now() at time zone 'utc')-interval '1 day')::date
 where user_id=current_setting('test.a')::uuid;
delete from public.receipt_scan_usage where user_id=current_setting('test.a')::uuid;
select public.record_pro_entitlement(current_setting('test.a')::uuid,false,null);
do $$ begin
 assert pg_temp.scan('test.a',gen_random_uuid()),'The limit did not reset in a new month';
 assert (select count(*)=1 from public.receipt_scan where user_id=current_setting('test.a')::uuid),'Earlier months kept';
end $$;
select 'ok 4 - five a day on Pro, and Free starts over each month' as result;

update auth.users set deleted_at=now() where id=current_setting('test.a')::uuid;
do $$ begin
 assert not exists(select 1 from public.receipt_scan where user_id=current_setting('test.a')::uuid)
  and not exists(select 1 from public.receipt_scan_usage where user_id=current_setting('test.a')::uuid),'A deleted account kept its count';
 assert exists(select 1 from public.receipt_scan where user_id=current_setting('test.b')::uuid),'Another account lost its count';
end $$;
select 'ok 5 - deleting the account removes its count' as result;
rollback;
