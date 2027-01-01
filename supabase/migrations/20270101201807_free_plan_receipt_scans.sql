-- AI receipt scans: 3 expenses a calendar month on Loam Free, 5 a day on Pro (UTC). An expense counts once,
-- however many photos it takes, and only if the model read something from one of them.

create table public.receipt_scan (
  user_id uuid not null references auth.users(id) on delete cascade,
  -- The app's ID for the expense form the photos are for.
  scan_id uuid not null,
  day date not null,
  photos integer not null default 0,
  -- Photos the model is reading right now. They hold the place until it answers.
  reading integer not null default 0,
  was_read boolean not null default false,
  -- When a photo was last sent. A reading that never finished stops counting after a while.
  sent_at timestamptz not null default now(),
  primary key (user_id, scan_id)
);
alter table public.receipt_scan enable row level security;
revoke all on table public.receipt_scan from public, anon, authenticated;

-- What the account has used of its current allowance.
create function private.receipt_scan_allowance(p_user_id uuid)
returns table(used integer, allowed integer, monthly boolean)
language sql stable security definer set search_path = '' as $$
  select
    (select count(*) from public.receipt_scan s
      where s.user_id = p_user_id and (s.was_read or (s.reading > 0 and s.sent_at > now() - interval '5 minutes')) and s.day >= case
        when plan.pro then (now() at time zone 'utc')::date
        else date_trunc('month', now() at time zone 'utc')::date
      end)::integer,
    case when plan.pro then 5 else 3 end,
    not plan.pro
  from (select private.has_pro(p_user_id) as pro) plan
$$;
revoke all on function private.receipt_scan_allowance(uuid) from public, anon, authenticated;

-- Lets one photo through to the model and returns the day it was let through, or null when a limit is reached.
-- receipt_scan_usage now counts photos sent today. It bounds the cost of scans that read nothing, which the
-- allowance doesn't count.
drop function public.take_receipt_scan_quota(uuid);
create function public.take_receipt_scan_quota(p_user_id uuid, p_scan_id uuid)
returns date
language plpgsql security definer set search_path = '' as $$
declare
  v_day date := (now() at time zone 'utc')::date;
  v_photos integer;
  v_counted boolean;
begin
  -- The counts span several rows, so calls for one account take turns.
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 10));
  delete from public.receipt_scan_usage where user_id = p_user_id and day < v_day;
  delete from public.receipt_scan where user_id = p_user_id and day < date_trunc('month', v_day::timestamp)::date;
  if coalesce((select u.count from public.receipt_scan_usage u where u.user_id = p_user_id and u.day = v_day), 0)
    >= (case when private.has_pro(p_user_id) then 25 else 10 end) then return null; end if;
  select s.photos, s.was_read or (s.reading > 0 and s.sent_at > now() - interval '5 minutes')
    into v_photos, v_counted
    from public.receipt_scan s where s.user_id = p_user_id and s.scan_id = p_scan_id;
  if v_photos >= 10 then return null; end if;
  -- An expense that already holds its place doesn't need another.
  if not coalesce(v_counted, false)
    and (select a.used >= a.allowed from private.receipt_scan_allowance(p_user_id) a) then return null; end if;
  insert into public.receipt_scan(user_id, scan_id, day) values (p_user_id, p_scan_id, v_day)
    on conflict (user_id, scan_id) do nothing;
  update public.receipt_scan set photos = photos + 1, reading = reading + 1, sent_at = now()
    where user_id = p_user_id and scan_id = p_scan_id;
  insert into public.receipt_scan_usage as usage (user_id, day, count)
    values (p_user_id, v_day, 1)
    on conflict (user_id, day) do update set count = usage.count + 1;
  return v_day;
end $$;
revoke all on function public.take_receipt_scan_quota(uuid, uuid) from public, anon, authenticated;
grant execute on function public.take_receipt_scan_quota(uuid, uuid) to service_role;

-- What became of a photo. p_answered says a model answered, which costs money; p_read that it found items.
create function public.finish_receipt_scan(p_user_id uuid, p_scan_id uuid, p_day date, p_answered boolean, p_read boolean)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 10));
  update public.receipt_scan set reading = greatest(reading - 1, 0), was_read = was_read or p_read
    where user_id = p_user_id and scan_id = p_scan_id;
  delete from public.receipt_scan where user_id = p_user_id and scan_id = p_scan_id and reading = 0 and not was_read;
  if not p_answered then
    delete from public.receipt_scan_usage where user_id = p_user_id and day = p_day and count = 1;
    if not found then
      update public.receipt_scan_usage set count = count - 1 where user_id = p_user_id and day = p_day;
    end if;
  end if;
end $$;
revoke all on function public.finish_receipt_scan(uuid, uuid, date, boolean, boolean) from public, anon, authenticated;
grant execute on function public.finish_receipt_scan(uuid, uuid, date, boolean, boolean) to service_role;

-- Same trigger function as before, now also dropping the scans.
create or replace function public.drop_receipt_scan_usage()
returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.receipt_scan_usage where user_id = new.id;
  delete from public.receipt_scan where user_id = new.id;
  return new;
end $$;

-- For the app's plan limits screen.
create function public.my_receipt_scan_allowance()
returns table(used integer, allowed integer, monthly boolean)
language sql stable security definer set search_path = '' as $$
  select a.used, a.allowed, a.monthly from private.receipt_scan_allowance(auth.uid()) a
  where public.current_account_is_active()
$$;
revoke all on function public.my_receipt_scan_allowance() from public, anon, authenticated;
grant execute on function public.my_receipt_scan_allowance() to authenticated;

notify pgrst, 'reload schema';
