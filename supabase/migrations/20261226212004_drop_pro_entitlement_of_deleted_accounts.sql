-- Deletion only soft-deletes the auth user, so the entitlement's cascade never ran, and a later
-- RevenueCat webhook could write the row again.

-- Same as before, except that a deleted account is ignored. The share lock serializes this with a
-- deletion in progress, which holds the profile row for update.
create or replace function public.record_pro_entitlement(p_account_id uuid, p_active boolean, p_expires_at timestamptz)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.profile where id = p_account_id and deleted_at is null for share;
  if not found then return; end if;
  if p_active then
    insert into private.pro_entitlement(account_id, expires_at) values (p_account_id, p_expires_at)
    on conflict (account_id) do update set expires_at = excluded.expires_at, synced_at = now();
  else
    delete from private.pro_entitlement where account_id = p_account_id;
  end if;
end;
$$;

create or replace function private.delete_closed_account_entitlement() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  delete from private.pro_entitlement where account_id=new.id;
  return null;
end $$;
revoke all on function private.delete_closed_account_entitlement() from public,anon,authenticated;

drop trigger if exists profile_closed_entitlement on public.profile;
create trigger profile_closed_entitlement after update of deleted_at on public.profile
  for each row when (old.deleted_at is null and new.deleted_at is not null)
  execute function private.delete_closed_account_entitlement();

delete from private.pro_entitlement e using public.profile p
where p.id=e.account_id and p.deleted_at is not null;
