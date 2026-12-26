-- Run with `supabase test db`. Runs the scheduled worker command; queued requests are rolled back.
begin;
select plan(10);

select public.configure_account_deletion_scheduler('https://scheduler-test.supabase.co', repeat('w', 32), repeat('n', 32));

select is((select schedule from cron.job where jobname = 'loam-account-deletion-worker'), '* * * * *',
  'the worker schedule is checked every minute');

-- Runs the worker's command as if at the given minute and returns how many requests it queued, so the
-- results don't depend on when the tests run.
create function pg_temp.command_at(p_minute integer) returns text language sql as $$
  select replace(command, 'extract(minute from now())::integer', p_minute::text)
  from cron.job where jobname = 'loam-account-deletion-worker'
$$;
create function pg_temp.worker_requests(p_minute integer) returns integer language plpgsql as $$
declare v_count integer;
begin
  delete from net.http_request_queue;
  execute pg_temp.command_at(p_minute);
  select count(*) into v_count from net.http_request_queue
    where url = 'https://scheduler-test.supabase.co/functions/v1/account-deletion-worker';
  return v_count;
end $$;

select ok(pg_temp.command_at(1) like '%where 1 \% 2 = 0%', 'the tests replace the clock minute in the command');

delete from private.account_deletion_operation;
select is(pg_temp.worker_requests(2), 1, 'with no jobs the worker is still called on even minutes');
select is(pg_temp.worker_requests(1), 0, 'with no jobs the worker is not called on odd minutes');

insert into auth.users(id,email) values('00000000-0000-4000-8000-0000000000c1','scheduler-c@example.invalid');
insert into private.account_deletion_operation(id,account_id,receipt_secret_hash,apple_subject,encrypted_revocation_credential)
  values('00000000-0000-4000-8000-0000000000d1','00000000-0000-4000-8000-0000000000c1','hash','subject','credential');
insert into private.account_deletion_job(operation_id) values('00000000-0000-4000-8000-0000000000d1');
select is(pg_temp.worker_requests(1), 1, 'a due job calls the worker on odd minutes too');

update private.account_deletion_job set leased_until = now() - interval '1 second';
select is(pg_temp.worker_requests(1), 1, 'a job with an expired lease is due');

update private.account_deletion_job set leased_until = now() + interval '5 minutes';
select is(pg_temp.worker_requests(1), 0, 'a leased job is not due');

update private.account_deletion_job set leased_until = null, run_after = now() + interval '1 minute';
select is(pg_temp.worker_requests(1), 0, 'a job waiting to retry is not due');

update private.account_deletion_job set run_after = now(), stage = 'needs_attention';
select is(pg_temp.worker_requests(1), 0, 'a job needing attention is not due');

update private.account_deletion_job set stage = 'complete';
select is(pg_temp.worker_requests(1), 0, 'a complete job is not due');

select * from finish();
rollback;
