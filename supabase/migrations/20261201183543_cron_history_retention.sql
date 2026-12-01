-- pg_cron logs every run in cron.job_run_details and never prunes it. The two
-- minute-by-minute account deletion schedules add about 2,900 rows a day, which
-- had grown the table to ~150 MB, most of each project's database size.
-- Keep a week of history, which is enough to debug a failing schedule. The
-- deletion health monitor reads its own heartbeat table, not this log.

do $$
begin
  if not exists (select 1 from cron.job where jobname = 'loam-cron-history-cleanup') then
    perform cron.schedule('loam-cron-history-cleanup', '17 3 * * *', $job$
      delete from cron.job_run_details
      where coalesce(end_time, start_time) < now() - interval '7 days';
    $job$);
  end if;
end $$;

-- Prune the existing backlog now instead of waiting for the first nightly run.
-- Deleting frees the rows for reuse but doesn't shrink the file; reclaiming the
-- disk needs a one-off `vacuum full cron.job_run_details;`, which can't run
-- inside a migration's transaction (see docs/database-maintenance.md).
delete from cron.job_run_details
where coalesce(end_time, start_time) < now() - interval '7 days';
