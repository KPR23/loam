-- App icons unlock as someone adds or takes part in expenses, and an unlocked icon stays unlocked.
-- Deleting an expense removes its row, so the count alone could go down. This keeps the highest count
-- each account has reached, on the server so it survives a reinstall and follows the account to
-- another phone. The app decides which count unlocks which icon.
-- A new highest count is a new row, never an update: one save can touch several people's shares in any
-- order, and two saves updating the same people's rows in opposite orders would deadlock.
-- Safe to run twice: loam-demo got it by hand, ahead of its deploy, to test the icons in Loam Dev.
create table if not exists private.app_icon_progress(
  user_id uuid not null references auth.users(id) on delete cascade,
  most_expenses integer not null check(most_expenses>0)
);
create index if not exists app_icon_progress_user on private.app_icon_progress(user_id,most_expenses);
alter table private.app_icon_progress enable row level security;
revoke all on private.app_icon_progress from public,anon,authenticated;

-- Records the account's current count if it is the highest yet, and returns the highest. An expense counts
-- once for whoever added it or accepted a share. Shares still waiting for an answer, or rejected, don't
-- count, even for the person who paid. Closed accounts and people without an account have no icons, so
-- they get no row.
-- Closing an account locks its profile for update first, so the key share lock here keeps a row from being
-- written for an account that is closing. Triggers already hold an expense or share that closing the account
-- needs, so they skip such an account (p_wait false) instead of waiting for it, which could deadlock.
create or replace function private.record_app_icon_progress(p_user_id uuid,p_wait boolean) returns integer
language plpgsql security definer set search_path='' as $$
declare v_count integer; v_most integer;
begin
  -- Deleting an auth user cascades to its expenses, and by then there is no user left to record.
  if p_wait then
    perform 1 from public.profile p join auth.users u on u.id=p.id
      where p.id=p_user_id and p.deleted_at is null and p.managed_by is null for key share of p;
  else
    perform 1 from public.profile p join auth.users u on u.id=p.id
      where p.id=p_user_id and p.deleted_at is null and p.managed_by is null for key share of p skip locked;
  end if;
  if not found then return 0; end if;
  select count(*) into v_count from (
    select e.id from public.expense e where e.created_by=p_user_id
    union
    select s.expense_id from public.expense_share s where s.user_id=p_user_id and s.status='accepted'
  ) mine;
  select coalesce(max(p.most_expenses),0) into v_most from private.app_icon_progress p where p.user_id=p_user_id;
  if v_count<=v_most then return v_most; end if;
  insert into private.app_icon_progress(user_id,most_expenses) values(p_user_id,v_count);
  return v_count;
end $$;
revoke all on function private.record_app_icon_progress(uuid,boolean) from public,anon,authenticated;

create or replace function public.app_icon_progress() returns integer
language plpgsql security definer set search_path='' as $$
declare v_most integer;
begin
  if not public.current_account_is_active() then raise exception 'Not authenticated'; end if;
  v_most:=private.record_app_icon_progress(auth.uid(),true);
  -- Lower counts are no longer needed. Rows another call is already removing are left to it.
  delete from private.app_icon_progress p where p.ctid=any(array(
    select o.ctid from private.app_icon_progress o
    where o.user_id=auth.uid() and o.most_expenses<v_most for update skip locked));
  return v_most;
end $$;
revoke all on function public.app_icon_progress() from public,anon,authenticated;
grant execute on function public.app_icon_progress() to authenticated;

-- The app asks for the count now and then, so a count reached in between is recorded just before it drops:
-- when an expense is deleted, or someone's accepted share is removed or stops being accepted.
create or replace function private.keep_app_icon_progress_of_expense() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  perform private.record_app_icon_progress(x.user_id,false) from (
    select old.created_by as user_id
    union select s.user_id from public.expense_share s where s.expense_id=old.id and s.status='accepted'
  ) x where x.user_id is not null order by x.user_id;
  return old;
end $$;
revoke all on function private.keep_app_icon_progress_of_expense() from public,anon,authenticated;
create or replace trigger expense_keep_icon_progress before delete on public.expense
  for each row execute function private.keep_app_icon_progress_of_expense();

create or replace function private.keep_app_icon_progress_of_share() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  -- Shares deleted along with their expense were recorded above.
  if exists(select 1 from public.expense where id=old.expense_id) then
    perform private.record_app_icon_progress(old.user_id,false);
  end if;
  return case when tg_op='DELETE' then old else new end;
end $$;
revoke all on function private.keep_app_icon_progress_of_share() from public,anon,authenticated;
create or replace trigger expense_share_deleted_keep_icon_progress before delete on public.expense_share
  for each row when (old.status='accepted') execute function private.keep_app_icon_progress_of_share();
create or replace trigger expense_share_changed_keep_icon_progress before update on public.expense_share
  for each row when (old.status='accepted' and (new.status<>'accepted' or new.user_id<>old.user_id))
  execute function private.keep_app_icon_progress_of_share();

-- Deleting an account only soft-deletes the auth user, so the cascade above doesn't run then.
create or replace function private.delete_closed_account_icon_progress() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  delete from private.app_icon_progress where user_id=new.id;
  return null;
end $$;
revoke all on function private.delete_closed_account_icon_progress() from public,anon,authenticated;
create or replace trigger profile_closed_icon_progress after update of deleted_at on public.profile
  for each row when (old.deleted_at is null and new.deleted_at is not null)
  execute function private.delete_closed_account_icon_progress();

notify pgrst,'reload schema';
