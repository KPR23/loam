-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..4' as plan;
select set_config('test.active',gen_random_uuid()::text,true),set_config('test.idle',gen_random_uuid()::text,true),
 set_config('test.excluded',gen_random_uuid()::text,true),set_config('test.placeholder',gen_random_uuid()::text,true),
 set_config('test.recurring',gen_random_uuid()::text,true);
insert into auth.users(id,email,last_sign_in_at) values
 (current_setting('test.active')::uuid,'metric-active@example.invalid',now() - interval '2 days'),
 (current_setting('test.idle')::uuid,'metric-idle@example.invalid',now() - interval '90 days'),
 (current_setting('test.excluded')::uuid,'metric-excluded@example.invalid',now()),
 (current_setting('test.placeholder')::uuid,'metric-placeholder@example.invalid',now()),
 (current_setting('test.recurring')::uuid,'metric-recurring@example.invalid',now() - interval '90 days');
update public.profile set managed_by=current_setting('test.active')::uuid where id=current_setting('test.placeholder')::uuid;
insert into private.metrics_excluded_account(user_id,reason) values(current_setting('test.excluded')::uuid,'test');
insert into public.expense(amount_minor,paid_by,created_by,title) values
 (1000,current_setting('test.recurring')::uuid,current_setting('test.recurring')::uuid,'x');

do $$ declare r text; begin
 foreach r in array array['anon','authenticated'] loop
   assert not has_table_privilege(r,'private.account_activity','SELECT'),r||' can read account activity';
   assert not has_table_privilege(r,'private.account_activity_summary','SELECT'),r||' can read the summary';
 end loop;
end $$;
select 'ok 1 - clients cannot read account metrics' as result;

set local role service_role;
do $$ begin
 assert (select count(*) from private.account_activity_summary)=1,'service_role cannot read the summary';
end $$;
reset role;
select 'ok 2 - service_role can read the summary' as result;

do $$ begin
 assert exists(select 1 from private.account_activity where user_id=current_setting('test.active')::uuid and last_active_at>now()-interval '7 days'),'Recent sign-in is not active';
 assert exists(select 1 from private.account_activity where user_id=current_setting('test.idle')::uuid and last_active_at<now()-interval '30 days'),'Idle account looks active';
 assert (select expense_count from private.account_activity where user_id=current_setting('test.recurring')::uuid)=1,'Expense not counted';
end $$;
select 'ok 3 - activity follows sign-ins and expenses' as result;

do $$ begin
 assert not exists(select 1 from private.account_activity where user_id in (current_setting('test.excluded')::uuid,current_setting('test.placeholder')::uuid)),'Excluded or placeholder account counted';
 update public.profile set deleted_at=now() where id=current_setting('test.idle')::uuid;
 assert not exists(select 1 from private.account_activity where user_id=current_setting('test.idle')::uuid),'Deleted account counted';
end $$;
select 'ok 4 - excluded, placeholder and deleted accounts are left out' as result;
rollback;
