-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..1' as plan;
do $$ declare a text; b text; begin
  perform setseed(0.5);
  a:=public.connection_code_value();
  perform setseed(0.5);
  b:=public.connection_code_value();
  assert a ~ '^[23456789ABCDEFGHJKLMNPQRSTUVWXYZ]{8}$','Code has the wrong shape';
  assert a<>b,'Codes follow the seed of random()';
end $$;
select 'ok 1 - connection codes come from the cryptographic generator' as result;
rollback;
