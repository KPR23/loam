-- How many receipt photos each account has had read by the model today, so one account can't run up
-- an unbounded bill. Only the scan-receipt function touches it, through take_receipt_scan_quota.
create table public.receipt_scan_usage (
  user_id uuid not null references auth.users(id) on delete cascade,
  day date not null,
  count integer not null check (count > 0),
  primary key (user_id, day)
);

alter table public.receipt_scan_usage enable row level security;
revoke all on table public.receipt_scan_usage from public, anon, authenticated;

-- Counts one scan for today (UTC) and says whether it was within the daily limit. Earlier days are
-- dropped on the way, so the table holds at most one row per account that has scanned.
create function public.take_receipt_scan_quota(p_user_id uuid)
returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_day date := (now() at time zone 'utc')::date;
  v_count integer;
begin
  delete from public.receipt_scan_usage where user_id = p_user_id and day < v_day;
  insert into public.receipt_scan_usage as usage (user_id, day, count)
    values (p_user_id, v_day, 1)
    on conflict (user_id, day) do update set count = usage.count + 1 where usage.count < 30
    returning usage.count into v_count;
  return v_count is not null;
end $$;

revoke all on function public.take_receipt_scan_quota(uuid) from public, anon, authenticated;
grant execute on function public.take_receipt_scan_quota(uuid) to service_role;

-- Deleting an account only soft-deletes its auth user, so the foreign key's cascade never runs.
create function public.drop_receipt_scan_usage()
returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.receipt_scan_usage where user_id = new.id;
  return new;
end $$;

revoke all on function public.drop_receipt_scan_usage() from public, anon, authenticated;

create trigger on_auth_user_soft_deleted_receipt_scans
  after update of deleted_at on auth.users
  for each row
  when (old.deleted_at is null and new.deleted_at is not null)
  execute function public.drop_receipt_scan_usage();
