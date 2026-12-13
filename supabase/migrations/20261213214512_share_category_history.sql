-- Filing your own share under a category now shows in the expense's history and in Activity, for that
-- person only (a category is personal, so nobody else sees it and nobody is notified).
-- The first filing of a share has no previous category: the history says the category was assigned
-- rather than changed. Filing the same category again records nothing.
--
-- Additive only: older app versions skip the new event kind.

alter table public.activity_event drop constraint if exists activity_event_kind_check;
alter table public.activity_event add constraint activity_event_kind_check check (kind in (
  'shared','accepted','rejected','edited','participant_removed','deleted','proposal_created','proposal_accepted',
  'proposal_rejected','auto_accepted','proposal_superseded','repayment_recorded','repayment_reversed','repayment_received',
  'wallet_title_corrected','wallet_merchant_corrected','wallet_category_corrected','refunded','refund_undone',
  'share_category_changed'
));

-- Filing a category is history only: it must not mark the person's earlier unread notifications for
-- the same expense as read (the automatic filing right after a share arrives would dismiss "shared").
create or replace function private.mark_replaced_activity_read() returns trigger
language plpgsql set search_path='' as $$
begin
  if new.kind='share_category_changed' then return null; end if;
  update public.activity_event set read_at=now()
  where audience_user_id=new.audience_user_id and id<>new.id and read_at is null
    and (expense_id=new.expense_id or repayment_id=new.repayment_id)
    and occurred_at<=new.occurred_at;
  return null;
end $$;

-- Unchanged from 20261208221111 except that it records the change in the caller's own history.
create or replace function public.set_share_category(p_expense_id uuid,p_category public.expense_category,p_custom_category_id uuid default null,p_only_if_unfiled boolean default false)
returns boolean language plpgsql security definer set search_path='' as $$
declare v_uid uuid:=auth.uid(); e public.expense; s public.expense_share;
begin
  if not public.current_account_is_active() then raise exception 'Not authenticated'; end if;
  if p_category is null then raise exception 'Category is required'; end if;
  select * into e from public.expense where id=p_expense_id;
  if not found or e.created_by=v_uid then raise exception 'Expense not found'; end if;
  if p_custom_category_id is not null then
    if p_category<>'other' then raise exception 'Custom categories are filed under Other'; end if;
    if not private.has_pro(v_uid) then raise exception 'Custom categories need Loam Pro'; end if;
    if not exists(select 1 from public.custom_category where id=p_custom_category_id and owner_id=v_uid) then raise exception 'Category not found'; end if;
  end if;
  select * into s from public.expense_share where expense_id=p_expense_id and user_id=v_uid and status='accepted' for update;
  if not found then raise exception 'Share not found'; end if;
  if coalesce(p_only_if_unfiled,false) and s.category is not null then return false; end if;

  update public.expense_share set category=p_category,custom_category_id=p_custom_category_id where id=s.id;

  if s.category is distinct from p_category or s.custom_category_id is distinct from p_custom_category_id then
    insert into public.activity_event(
      audience_user_id,kind,actor_id,expense_id,expense_title,category,
      previous_category,previous_custom_category_id,previous_category_label,category_label,
      affected_share_minor,expense_total_minor,currency
    ) values (v_uid,'share_category_changed',v_uid,e.id,coalesce(nullif(e.title,''),e.merchant,initcap(e.category::text)),p_category,
      s.category,s.custom_category_id,
      case when s.category is not null then private.category_label(s.category,s.custom_category_id) end,
      private.category_label(p_category,p_custom_category_id),s.amount_minor,e.amount_minor,e.currency);
  end if;
  return true;
end $$;

notify pgrst,'reload schema';
