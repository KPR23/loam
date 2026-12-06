alter table public.expense add column title_corrected_by_ai boolean not null default false;
alter table public.activity_event add column previous_expense_title text, add column used_apple_intelligence boolean;
alter table public.activity_event drop constraint activity_event_kind_check;
alter table public.activity_event add constraint activity_event_kind_check check (kind in (
  'shared','accepted','rejected','edited','participant_removed','deleted','proposal_created','proposal_accepted',
  'proposal_rejected','auto_accepted','proposal_superseded','repayment_recorded','repayment_reversed','repayment_received',
  'wallet_title_corrected'
));

-- A manual rename clears the label on the current title. The correction RPC
-- explicitly sets it when the initial title is replaced by a model result.
create function private.clear_stale_title_attribution()
returns trigger language plpgsql set search_path='' as $$
begin
  if new.title_corrected_by_ai=old.title_corrected_by_ai then
    new.title_corrected_by_ai:=false;
  end if;
  return new;
end $$;
revoke all on function private.clear_stale_title_attribution() from public,anon,authenticated;
create trigger expense_clear_stale_title_attribution before update of title on public.expense
  for each row when (new.title is distinct from old.title)
  execute function private.clear_stale_title_attribution();

-- A correction and its owner-only history entry commit together. The original title
-- and initial version make a late or duplicate correction harmless after an edit.
create function private.correct_wallet_title(p_expense_id uuid,p_user_id uuid,p_original_title text,p_title text,p_used_apple_intelligence boolean)
returns boolean language plpgsql set search_path='' as $$
declare
  e public.expense;
  v_uid uuid := auth.uid();
begin
  if v_uid is null or p_user_id is distinct from v_uid or not public.current_account_is_active()
    or p_original_title is null or p_title is null or nullif(btrim(p_title),'') is null
    or p_title=p_original_title then return false; end if;

  update public.expense as target
  set title=p_title, title_corrected_by_ai=coalesce(p_used_apple_intelligence,false),
    version=target.version+1, updated_at=now()
  where target.id=p_expense_id and target.created_by=v_uid and target.paid_by=v_uid
    and target.version=1 and target.title=p_original_title and target.recurring_id is null
    and not exists(select 1 from public.expense_share s where s.expense_id=target.id and s.user_id<>v_uid)
  returning target.* into e;
  if not found then return false; end if;

  insert into public.activity_event(
    audience_user_id,kind,actor_id,expense_id,expense_title,previous_expense_title,used_apple_intelligence,
    category,affected_share_minor,expense_total_minor,currency
  ) values (v_uid,'wallet_title_corrected',v_uid,e.id,e.title,p_original_title,e.title_corrected_by_ai,
    e.category,e.amount_minor,e.amount_minor,e.currency);
  return true;
end $$;
revoke all on function private.correct_wallet_title(uuid,uuid,text,text,boolean) from public,anon,authenticated;

create function public.correct_wallet_title(p_expense_id uuid,p_user_id uuid,p_original_title text,p_title text,p_used_apple_intelligence boolean default false)
returns boolean language sql security definer set search_path='' as $$
  select private.correct_wallet_title(p_expense_id,p_user_id,p_original_title,p_title,p_used_apple_intelligence)
$$;
revoke all on function public.correct_wallet_title(uuid,uuid,text,text,boolean) from public,anon,authenticated;
grant execute on function public.correct_wallet_title(uuid,uuid,text,text,boolean) to authenticated;

drop function public.expense_activity(uuid);
create function public.expense_activity(p_expense_id uuid)
returns table(id uuid,audience_user_id uuid,occurred_at timestamptz,kind text,actor_id uuid,actor_name text,
  recipient_id uuid,recipient_name text,recipient_names text[],recipient_ids uuid[],expense_id uuid,repayment_id uuid,expense_title text,
  category public.expense_category,affected_share_minor integer,expense_total_minor integer,currency text,
  previous_expense_title text,used_apple_intelligence boolean)
language sql stable security definer set search_path='' as $$
  select a.id,a.audience_user_id,a.occurred_at,a.kind,a.actor_id,public.activity_name(a.actor_id),
    a.recipient_id,case when a.recipient_id is not null then public.activity_name(a.recipient_id) end,
    array(select public.activity_name(r.id) from unnest(a.recipient_ids) with ordinality r(id,n) order by r.n),
    a.recipient_ids,a.expense_id,a.repayment_id,a.expense_title,a.category,a.affected_share_minor,a.expense_total_minor,a.currency,
    a.previous_expense_title,a.used_apple_intelligence
  from (select * from public.activity_event e
    where public.current_account_is_active() and e.audience_user_id=auth.uid() and e.expense_id=p_expense_id
    order by e.occurred_at desc,e.id desc limit 200) a
  order by a.occurred_at,a.id
$$;
revoke all on function public.expense_activity(uuid) from public,anon,authenticated;
grant execute on function public.expense_activity(uuid) to authenticated;

notify pgrst,'reload schema';
