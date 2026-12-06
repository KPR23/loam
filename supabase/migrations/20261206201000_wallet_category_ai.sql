-- Apple Pay payments get their category from Apple Intelligence after saving, like the
-- merchant name does. The change shows in the expense's history with the category it replaced,
-- and either AI change (category or merchant) can be reverted from there.
--
-- Additive only: older app versions never read the new columns and skip the new event kind.

alter table public.expense
  add column category_corrected_by_ai boolean not null default false,
  -- How many of this expense's versions came from an AI correction. An AI correction only applies
  -- while every version so far was one, so any edit by the member (or a revert) ends AI changes
  -- to the expense for good.
  add column ai_corrections smallint not null default 0;
-- Expenses that were corrected before this column existed: the merchant correction made version 2.
update public.expense set ai_corrections=1 where version=2 and merchant_corrected_by_ai;

alter table public.activity_event
  add column previous_category public.expense_category,
  add column previous_custom_category_id uuid,
  add column previous_category_label text,
  add column category_label text;

-- A manual change to the category clears the AI label, like the merchant's.
create function private.clear_stale_category_attribution()
returns trigger language plpgsql set search_path='' as $$
begin
  if new.category_corrected_by_ai=old.category_corrected_by_ai then
    new.category_corrected_by_ai:=false;
  end if;
  return new;
end $$;
revoke all on function private.clear_stale_category_attribution() from public,anon,authenticated;
create trigger expense_clear_stale_category_attribution before update of category,custom_category_id on public.expense
  for each row when (new.category is distinct from old.category or new.custom_category_id is distinct from old.custom_category_id)
  execute function private.clear_stale_category_attribution();

-- Drop whatever kind check is current (refund migration may have renamed it) and rebuild with
-- wallet_category_corrected while keeping refunded / refund_undone from 20261206190000.
do $$ declare c record; begin
  for c in select conname from pg_constraint
    where conrelid='public.activity_event'::regclass and contype='c' and pg_get_constraintdef(oid) like '%kind%'
  loop execute format('alter table public.activity_event drop constraint %I',c.conname); end loop;
end $$;
alter table public.activity_event add constraint activity_event_kind_check check (kind in (
  'shared','accepted','rejected','edited','participant_removed','deleted','proposal_created','proposal_accepted',
  'proposal_rejected','auto_accepted','proposal_superseded','repayment_recorded','repayment_reversed','repayment_received',
  'wallet_title_corrected','wallet_merchant_corrected','wallet_category_corrected','refunded','refund_undone'
));

-- Unchanged from 20261206161600 except that it applies while every version so far was an AI
-- correction (not only to version 1), so a category correction can follow a merchant one.
create or replace function private.correct_wallet_merchant(p_expense_id uuid,p_user_id uuid,p_original_merchant text,p_merchant text,p_used_apple_intelligence boolean)
returns boolean language plpgsql set search_path='' as $$
declare
  e public.expense;
  v_uid uuid := auth.uid();
begin
  if v_uid is null or p_user_id is distinct from v_uid or not public.current_account_is_active()
    or p_original_merchant is null or nullif(btrim(p_merchant),'') is null
    or p_merchant=p_original_merchant or char_length(p_merchant)>200 then return false; end if;

  update public.expense as target
  set merchant=btrim(p_merchant), merchant_corrected_by_ai=coalesce(p_used_apple_intelligence,false),
    version=target.version+1, ai_corrections=target.ai_corrections+1, updated_at=now()
  where target.id=p_expense_id and target.created_by=v_uid and target.paid_by=v_uid
    and target.version=1+target.ai_corrections and target.merchant=p_original_merchant and target.recurring_id is null
    and not exists(select 1 from public.activity_event h where h.expense_id=target.id and h.kind='wallet_merchant_corrected')
    and not exists(select 1 from public.expense_share s where s.expense_id=target.id and s.user_id<>v_uid)
  returning target.* into e;
  if not found then return false; end if;

  insert into public.activity_event(
    audience_user_id,kind,actor_id,expense_id,expense_title,previous_expense_title,used_apple_intelligence,
    category,affected_share_minor,expense_total_minor,currency
  ) values (v_uid,'wallet_merchant_corrected',v_uid,e.id,e.merchant,p_original_merchant,e.merchant_corrected_by_ai,
    e.category,e.amount_minor,e.amount_minor,e.currency);
  return true;
end $$;

-- A category is a built-in key ('dining') or the id of one of the member's custom categories.
create function private.category_label(p_category public.expense_category,p_custom uuid) returns text
language sql stable set search_path='' as $$
  select coalesce((select c.name from public.custom_category c where c.id=p_custom),p_category::text)
$$;
revoke all on function private.category_label(public.expense_category,uuid) from public,anon,authenticated;

create function private.correct_wallet_category(p_expense_id uuid,p_user_id uuid,p_original text,p_category text,p_used_apple_intelligence boolean)
returns boolean language plpgsql set search_path='' as $$
declare
  e public.expense;
  v_uid uuid := auth.uid();
  v_new_custom uuid; v_new public.expense_category; v_old_custom uuid; v_old public.expense_category;
begin
  if v_uid is null or p_user_id is distinct from v_uid or not public.current_account_is_active()
    or nullif(p_original,'') is null or nullif(p_category,'') is null or p_category=p_original then return false; end if;
  begin
    if p_category ~ '^[0-9a-fA-F-]{36}$' then v_new:='other'; v_new_custom:=p_category::uuid; else v_new:=p_category::public.expense_category; end if;
    if p_original ~ '^[0-9a-fA-F-]{36}$' then v_old:='other'; v_old_custom:=p_original::uuid; else v_old:=p_original::public.expense_category; end if;
  exception when others then return false; end;
  if v_new_custom is not null and not exists(select 1 from public.custom_category where id=v_new_custom and owner_id=v_uid) then return false; end if;

  update public.expense as target
  set category=v_new, custom_category_id=v_new_custom, category_corrected_by_ai=coalesce(p_used_apple_intelligence,false),
    version=target.version+1, ai_corrections=target.ai_corrections+1, updated_at=now()
  where target.id=p_expense_id and target.created_by=v_uid and target.paid_by=v_uid
    and target.version=1+target.ai_corrections and target.recurring_id is null
    and target.category=v_old and target.custom_category_id is not distinct from v_old_custom
    and not exists(select 1 from public.activity_event h where h.expense_id=target.id and h.kind='wallet_category_corrected')
    and not exists(select 1 from public.expense_share s where s.expense_id=target.id and s.user_id<>v_uid)
  returning target.* into e;
  if not found then return false; end if;

  insert into public.activity_event(
    audience_user_id,kind,actor_id,expense_id,expense_title,used_apple_intelligence,category,
    previous_category,previous_custom_category_id,previous_category_label,category_label,
    affected_share_minor,expense_total_minor,currency
  ) values (v_uid,'wallet_category_corrected',v_uid,e.id,coalesce(nullif(e.title,''),e.merchant,initcap(e.category::text)),
    e.category_corrected_by_ai,e.category,v_old,v_old_custom,private.category_label(v_old,v_old_custom),
    private.category_label(e.category,e.custom_category_id),e.amount_minor,e.amount_minor,e.currency);
  return true;
end $$;
revoke all on function private.correct_wallet_category(uuid,uuid,text,text,boolean) from public,anon,authenticated;

create function public.correct_wallet_category(p_expense_id uuid,p_user_id uuid,p_original text,p_category text,p_used_apple_intelligence boolean default false)
returns boolean language sql security definer set search_path='' as $$
  select private.correct_wallet_category(p_expense_id,p_user_id,p_original,p_category,p_used_apple_intelligence)
$$;
revoke all on function public.correct_wallet_category(uuid,uuid,text,text,boolean) from public,anon,authenticated;
grant execute on function public.correct_wallet_category(uuid,uuid,text,text,boolean) to authenticated;

-- Puts back what the latest AI correction of a field replaced. Only while the expense still shows
-- that correction (any manual change clears its label). The revert counts as the member's own
-- change, so the AI never touches the field, or the expense, again.
create function private.revert_wallet_correction(p_expense_id uuid,p_field text) returns boolean
language plpgsql set search_path='' as $$
declare
  v_uid uuid := auth.uid();
  a public.activity_event;
  n integer;
begin
  if v_uid is null or not public.current_account_is_active() or p_field not in ('merchant','category') then return false; end if;
  select * into a from public.activity_event
    where expense_id=p_expense_id and audience_user_id=v_uid
      and kind=case p_field when 'merchant' then 'wallet_merchant_corrected' else 'wallet_category_corrected' end
    order by occurred_at desc,id desc limit 1;
  if not found then return false; end if;

  if p_field='merchant' then
    update public.expense set merchant=a.previous_expense_title,merchant_corrected_by_ai=false,version=version+1,updated_at=now()
      where id=p_expense_id and created_by=v_uid and merchant_corrected_by_ai and merchant=a.expense_title
        and a.previous_expense_title is not null;
  else
    if a.previous_custom_category_id is not null and not exists(
      select 1 from public.custom_category where id=a.previous_custom_category_id and owner_id=v_uid) then return false; end if;
    update public.expense set category=a.previous_category,custom_category_id=a.previous_custom_category_id,
      category_corrected_by_ai=false,version=version+1,updated_at=now()
      where id=p_expense_id and created_by=v_uid and category_corrected_by_ai and a.previous_category is not null;
  end if;
  get diagnostics n=row_count;
  return n=1;
end $$;
revoke all on function private.revert_wallet_correction(uuid,text) from public,anon,authenticated;

create function public.revert_wallet_correction(p_expense_id uuid,p_field text) returns boolean
language sql security definer set search_path='' as $$
  select private.revert_wallet_correction(p_expense_id,p_field)
$$;
revoke all on function public.revert_wallet_correction(uuid,text) from public,anon,authenticated;
grant execute on function public.revert_wallet_correction(uuid,text) to authenticated;

drop function public.expense_activity(uuid);
create function public.expense_activity(p_expense_id uuid)
returns table(id uuid,audience_user_id uuid,occurred_at timestamptz,kind text,actor_id uuid,actor_name text,
  recipient_id uuid,recipient_name text,recipient_names text[],recipient_ids uuid[],expense_id uuid,repayment_id uuid,expense_title text,
  category public.expense_category,affected_share_minor integer,expense_total_minor integer,currency text,
  previous_expense_title text,used_apple_intelligence boolean,previous_category_label text,category_label text)
language sql stable security definer set search_path='' as $$
  select a.id,a.audience_user_id,a.occurred_at,a.kind,a.actor_id,public.activity_name(a.actor_id),
    a.recipient_id,case when a.recipient_id is not null then public.activity_name(a.recipient_id) end,
    array(select public.activity_name(r.id) from unnest(a.recipient_ids) with ordinality r(id,n) order by r.n),
    a.recipient_ids,a.expense_id,a.repayment_id,a.expense_title,a.category,a.affected_share_minor,a.expense_total_minor,a.currency,
    a.previous_expense_title,a.used_apple_intelligence,a.previous_category_label,a.category_label
  from (select * from public.activity_event e
    where public.current_account_is_active() and e.audience_user_id=auth.uid() and e.expense_id=p_expense_id
    order by e.occurred_at desc,e.id desc limit 200) a
  order by a.occurred_at,a.id
$$;
revoke all on function public.expense_activity(uuid) from public,anon,authenticated;
grant execute on function public.expense_activity(uuid) to authenticated;

notify pgrst,'reload schema';
