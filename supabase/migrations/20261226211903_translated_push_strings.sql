-- Push text is translated on the phone from the app's string catalog. A build can
-- only do that for the keys it shipped with, so it says which set it has when it
-- registers; 0 means none, and send-push keeps sending it English text.

alter table private.push_device add column push_strings integer not null default 0;

create function public.register_push_device(p_token text,p_environment text,p_push_strings integer) returns void
language plpgsql security definer set search_path='' as $$
declare v_token text:=lower(trim(coalesce(p_token,'')));
begin
  if not public.current_account_is_active() then raise exception 'Not authenticated'; end if;
  if v_token !~ '^[0-9a-f]{32,200}$' or p_environment not in ('sandbox','production') then
    raise exception 'Invalid device' using errcode='22023';
  end if;
  insert into private.push_device(token,user_id,environment,push_strings)
  values(v_token,auth.uid(),p_environment,greatest(coalesce(p_push_strings,0),0))
  on conflict(token) do update set user_id=excluded.user_id,environment=excluded.environment,
    push_strings=excluded.push_strings,updated_at=now();
  -- Reinstalls mint new tokens; keep only the newest few per account.
  delete from private.push_device where user_id=auth.uid() and token in(
    select token from private.push_device where user_id=auth.uid() order by updated_at desc,token offset 10);
end $$;
revoke all on function public.register_push_device(text,text,integer) from public,anon,authenticated;
grant execute on function public.register_push_device(text,text,integer) to authenticated;

-- Builds that predate the translated strings still call this.
create or replace function public.register_push_device(p_token text,p_environment text) returns void
language sql security definer set search_path='' as $$
  select public.register_push_device(p_token,p_environment,0)
$$;

-- Same as before, plus each device's push_strings.
create or replace function public.push_event_context(p_event_id uuid) returns table(
  user_id uuid,kind text,actor_id uuid,actor_name text,recipient_id uuid,recipient_name text,
  expense_id uuid,repayment_id uuid,expense_title text,affected_share_minor integer,currency text,
  badge integer,devices jsonb)
language sql stable security definer set search_path='' as $$
  select a.audience_user_id,a.kind,a.actor_id,public.activity_name(a.actor_id),a.recipient_id,
    case when a.recipient_id is not null then public.activity_name(a.recipient_id) end,
    a.expense_id,a.repayment_id,a.expense_title,a.affected_share_minor,a.currency,
    (select count(*)::integer from (select 1 from public.activity_event u
      where u.audience_user_id=a.audience_user_id and u.read_at is null and u.seen_at is null limit 100) c),
    (select coalesce(jsonb_agg(jsonb_build_object('token',d.token,'environment',d.environment,
      'push_strings',d.push_strings)),'[]'::jsonb)
      from private.push_device d where d.user_id=a.audience_user_id)
  from public.activity_event a
  join public.profile pr on pr.id=a.audience_user_id and pr.deleted_at is null
  left join private.notification_preference p on p.user_id=a.audience_user_id
  where a.id=p_event_id and a.read_at is null and a.audience_user_id<>a.actor_id
    and case private.notification_category(a.kind)
      when 'requests' then coalesce(p.requests,true) when 'replies' then coalesce(p.replies,true)
      when 'repayments' then coalesce(p.repayments,true) else coalesce(p.changes,true) end
    and exists(select 1 from private.push_device d where d.user_id=a.audience_user_id)
$$;
revoke all on function public.push_event_context(uuid) from public,anon,authenticated;
grant execute on function public.push_event_context(uuid) to service_role;

notify pgrst,'reload schema';
