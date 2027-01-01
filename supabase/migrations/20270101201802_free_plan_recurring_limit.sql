-- Loam Free includes two repeating expenses. Only starting one is limited: rules made on Pro keep
-- running, and can still be edited or stopped.
create function private.enforce_free_recurring_limit()
returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not new.is_active or private.has_pro(new.owner_user_id) then return new; end if;
  if tg_op = 'INSERT' then
    -- An upsert of a rule that already exists fires this too; its update is checked on its own.
    if exists(select 1 from public.recurring_rule r where r.id = new.id) then return new; end if;
  elsif old.is_active and (old.end_date is null or old.next_occurrence <= old.end_date) then
    -- It already has its place. An ended rule doesn't, so giving it new dates is checked like a start.
    return new;
  end if;
  if new.next_occurrence > new.end_date then return new; end if;
  perform pg_advisory_xact_lock(hashtextextended(new.owner_user_id::text, 9));
  if (
    select count(*) from public.recurring_rule r
    where r.owner_user_id = new.owner_user_id and r.id <> new.id and r.is_active
      and (r.end_date is null or r.next_occurrence <= r.end_date)
  ) >= 2 then
    raise exception 'The free plan includes 2 repeating expenses.';
  end if;
  return new;
end $$;
revoke all on function private.enforce_free_recurring_limit() from public, anon, authenticated;

create trigger enforce_free_recurring_limit
  before insert or update of is_active, end_date, next_occurrence on public.recurring_rule
  for each row execute function private.enforce_free_recurring_limit();
