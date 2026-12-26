-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..1' as plan;
select set_config('test.a',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'avatar-path@example.invalid');
set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
insert into storage.objects(bucket_id,name) values('avatars',current_setting('test.a')||'/avatar.jpg');
do $$ begin
  begin
    insert into storage.objects(bucket_id,name) values('avatars',current_setting('test.a')||'/nested/avatar.jpg');
    raise exception 'Nested avatar upload was allowed';
  exception when insufficient_privilege then null; end;
end $$;
select 'ok 1 - avatars can only be uploaded directly under the account folder' as result;
rollback;
