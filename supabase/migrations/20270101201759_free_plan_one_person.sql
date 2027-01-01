-- Loam Free includes one person, with or without an account. Joining someone else's code stays free, and
-- nobody added earlier is removed. Renaming someone without an account no longer needs Pro.

create or replace function public.create_placeholder_friend(p_name text)
returns table(user_id uuid, display_name text)
language plpgsql security definer set search_path='' as $$
declare v_uid uuid:=auth.uid(); v_name text:=btrim(coalesce(p_name,'')); v_id uuid:=gen_random_uuid();
begin
  if not public.current_account_is_active() then raise exception 'Not authenticated'; end if;
  if v_name='' or length(v_name)>100 then raise exception 'Name must be 1 to 100 characters'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text,7));
  if (select count(*) from public.profile p where p.managed_by=v_uid and p.deleted_at is null)>=20 then
    raise exception 'You can add up to 20 people without an account.';
  end if;
  if not private.has_pro(v_uid) then
    -- A redemption in flight holds its code's lock, so the check below sees its connection.
    perform 1 from public.connection_invitation i
    where i.created_by=v_uid and i.accepted_at is null and i.expires_at>now()
    for update;
    if exists(
      select 1 from public.user_connection c
      join public.profile p on p.id=case when c.user_a=v_uid then c.user_b else c.user_a end
      where v_uid in (c.user_a,c.user_b) and c.accepted_at is not null and p.deleted_at is null
    ) then raise exception 'People without an account need Loam Pro'; end if;
    -- This person takes the free place, so a code made earlier must not add another.
    update public.connection_invitation i set expires_at=now()
    where i.created_by=v_uid and i.accepted_at is null and i.expires_at>now();
  end if;
  -- The profile comes from the signup trigger, named from the metadata.
  insert into auth.users(id,email,aud,role,banned_until,raw_user_meta_data)
  values(v_id,'placeholder-'||v_id||'@placeholder.invalid','authenticated','authenticated','infinity',jsonb_build_object('full_name',v_name));
  update public.profile set display_name=v_name,managed_by=v_uid,auto_accept_expenses=true where id=v_id;
  insert into public.user_connection(user_a,user_b,created_by,accepted_at)
  values(least(v_uid,v_id),greatest(v_uid,v_id),v_uid,now());
  return query select v_id,v_name;
end $$;
-- Only the account that added the person can rename them, on any plan.
create or replace function public.rename_placeholder_friend(p_user_id uuid, p_name text)
returns table(user_id uuid, display_name text)
language plpgsql security definer set search_path='' as $$
declare v_name text:=btrim(coalesce(p_name,''));
begin
  if not public.current_account_is_active() then raise exception 'Not authenticated'; end if;
  if v_name='' or length(v_name)>100 then raise exception 'Name must be 1 to 100 characters'; end if;
  update public.profile p set display_name=v_name
  where p.id=p_user_id and p.managed_by=auth.uid() and p.deleted_at is null;
  if not found then raise exception 'Friend not found'; end if;
  return query select p_user_id,v_name;
end $$;
-- Same function as before, except that someone without an account now fills the free place.
create or replace function public.create_connection_invitation()
returns table(code text, expires_at timestamptz, error_code text)
language plpgsql security definer set search_path = '' as $$
declare v_user_id uuid := (select auth.uid()); v_code text; v_expiry timestamptz := now() + interval '24 hours';
begin
  if v_user_id is null then raise exception 'Not authenticated'; end if;
  if not exists (select 1 from public.profile p where p.id = v_user_id and p.deleted_at is null) then raise exception 'Account unavailable'; end if;
  -- Shared with create_placeholder_friend, so the free place can't be filled twice at once.
  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text,7));
  perform 1 from public.connection_invitation as i
  where i.created_by = v_user_id and i.accepted_at is null and i.expires_at > now()
  for update;
  if not private.has_pro(v_user_id) and (
    select count(*) from public.user_connection c
    join public.profile p on p.id = case when c.user_a = v_user_id then c.user_b else c.user_a end
    where v_user_id in (c.user_a, c.user_b) and c.accepted_at is not null and p.deleted_at is null
  ) >= 1 then
    return query select null::text, null::timestamptz, 'pro_required'::text;
    return;
  end if;
  perform public.assert_connection_code_rate('create', 10, interval '1 hour');
  update public.connection_invitation as i
  set expires_at = now()
  where i.created_by = v_user_id and i.accepted_at is null and i.expires_at > now();
  loop
    v_code := public.connection_code_value();
    begin
      insert into public.connection_invitation(code, created_by, expires_at) values (v_code, v_user_id, v_expiry);
      exit;
    exception when unique_violation then end;
  end loop;
  return query select v_code, v_expiry, null::text;
end;
$$;
-- Oldest first: the app keeps the first one usable in new splits on Free.
create or replace function public.list_placeholder_friends() returns table(user_id uuid)
language sql stable security definer set search_path='' as $$
  select p.id from public.profile p
  join public.user_connection c on c.user_a=least(auth.uid(),p.id) and c.user_b=greatest(auth.uid(),p.id)
  where public.current_account_is_active() and p.managed_by=auth.uid() and p.deleted_at is null
  order by c.created_at, p.id
$$;

notify pgrst, 'reload schema';
