-- The account deletion worker's schedule called the edge function every minute, although there is
-- almost never a deletion job. It now calls it when a job is due, and otherwise every second minute,
-- which stays well within the monitor's five-minute heartbeat threshold. The schedule itself remains
-- every minute, so deletions start as quickly as before.

create or replace function public.configure_account_deletion_scheduler(p_project_url text, p_worker_key text, p_notifier_key text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_secret_id uuid; v_job_id bigint;
begin
  if p_project_url !~ '^https://[a-z0-9-]+[.]supabase[.]co$' or length(p_worker_key) < 32 or length(p_notifier_key) < 32 then
    raise exception 'Invalid account deletion scheduler configuration';
  end if;
  select id into v_secret_id from vault.secrets where name = 'project_url';
  if v_secret_id is null then perform vault.create_secret(p_project_url, 'project_url', 'Supabase project URL for Loam deletion workers');
  else perform vault.update_secret(v_secret_id, p_project_url, 'project_url', 'Supabase project URL for Loam deletion workers'); end if;
  select id into v_secret_id from vault.secrets where name = 'deletion_worker_key';
  if v_secret_id is null then perform vault.create_secret(p_worker_key, 'deletion_worker_key', 'Credential for the Loam account deletion worker');
  else perform vault.update_secret(v_secret_id, p_worker_key, 'deletion_worker_key', 'Credential for the Loam account deletion worker'); end if;
  select id into v_secret_id from vault.secrets where name = 'deletion_notifier_key';
  if v_secret_id is null then perform vault.create_secret(p_notifier_key, 'deletion_notifier_key', 'Credential for the Loam account deletion notifier');
  else perform vault.update_secret(v_secret_id, p_notifier_key, 'deletion_notifier_key', 'Credential for the Loam account deletion notifier'); end if;

  if not exists (select 1 from cron.job where jobname = 'loam-account-deletion-worker') then
    select cron.schedule('loam-account-deletion-worker', '* * * * *', $job$
      select net.http_post(
        url := (select decrypted_secret from vault.decrypted_secrets where name = 'project_url') || '/functions/v1/account-deletion-worker',
        headers := jsonb_build_object('Content-Type', 'application/json', 'X-Deletion-Worker-Key',
          (select decrypted_secret from vault.decrypted_secrets where name = 'deletion_worker_key')),
        body := '{}'::jsonb, timeout_milliseconds := 55000
      )
      -- Even minutes keep the heartbeat and receipt purge running; other minutes only for a due job.
      where extract(minute from now())::integer % 2 = 0
        -- The same test as claim_account_deletion_job.
        or exists (
          select 1 from private.account_deletion_job
          where run_after <= now() and (leased_until is null or leased_until < now())
            and stage not in ('complete', 'needs_attention')
        );
    $job$) into v_job_id;
  end if;
  if not exists (select 1 from cron.job where jobname = 'loam-account-deletion-notifier') then
    select cron.schedule('loam-account-deletion-notifier', '*/4 * * * *', $job$
      select net.http_post(
        url := (select decrypted_secret from vault.decrypted_secrets where name = 'project_url') || '/functions/v1/account-deletion-notifier',
        headers := jsonb_build_object('Content-Type', 'application/json', 'X-Deletion-Notifier-Key',
          (select decrypted_secret from vault.decrypted_secrets where name = 'deletion_notifier_key')),
        body := '{}'::jsonb, timeout_milliseconds := 30000
      );
    $job$) into v_job_id;
  end if;
end $$;
revoke all on function public.configure_account_deletion_scheduler(text,text,text) from public, anon, authenticated;
grant execute on function public.configure_account_deletion_scheduler(text,text,text) to service_role;

-- Projects that already have the schedule.
select cron.alter_job(jobid, command := $job$
      select net.http_post(
        url := (select decrypted_secret from vault.decrypted_secrets where name = 'project_url') || '/functions/v1/account-deletion-worker',
        headers := jsonb_build_object('Content-Type', 'application/json', 'X-Deletion-Worker-Key',
          (select decrypted_secret from vault.decrypted_secrets where name = 'deletion_worker_key')),
        body := '{}'::jsonb, timeout_milliseconds := 55000
      )
      -- Even minutes keep the heartbeat and receipt purge running; other minutes only for a due job.
      where extract(minute from now())::integer % 2 = 0
        -- The same test as claim_account_deletion_job.
        or exists (
          select 1 from private.account_deletion_job
          where run_after <= now() and (leased_until is null or leased_until < now())
            and stage not in ('complete', 'needs_attention')
        );
    $job$)
from cron.job where jobname = 'loam-account-deletion-worker';
