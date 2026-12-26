-- A refunded expense can't be edited, but the creator could still undo an Apple Intelligence
-- change on it. Same body as before, plus the refunded check.
create or replace function private.revert_wallet_correction(p_expense_id uuid,p_field text) returns boolean
language plpgsql set search_path='' as $$
declare
  v_uid uuid := auth.uid();
  a public.activity_event;
  e public.expense;
begin
  if v_uid is null or not public.current_account_is_active() or p_field not in ('merchant','category') then return false; end if;
  select * into a from public.activity_event
    where expense_id=p_expense_id and audience_user_id=v_uid
      and kind=case p_field when 'merchant' then 'wallet_merchant_corrected' else 'wallet_category_corrected' end
    order by occurred_at desc,id desc limit 1;
  if not found then return false; end if;

  if p_field='merchant' then
    update public.expense set merchant=a.previous_expense_title,merchant_corrected_by_ai=false,version=version+1,updated_at=now()
      where id=p_expense_id and created_by=v_uid and refunded_at is null and merchant_corrected_by_ai and merchant=a.expense_title
        and a.previous_expense_title is not null
      returning * into e;
    if not found then return false; end if;
    insert into public.activity_event(
      audience_user_id,kind,actor_id,expense_id,expense_title,previous_expense_title,category,
      affected_share_minor,expense_total_minor,currency
    ) values (v_uid,'wallet_merchant_reverted',v_uid,e.id,e.merchant,a.expense_title,e.category,
      e.amount_minor,e.amount_minor,e.currency);
  else
    if a.previous_custom_category_id is not null and not exists(
      select 1 from public.custom_category where id=a.previous_custom_category_id and owner_id=v_uid) then return false; end if;
    update public.expense set category=a.previous_category,custom_category_id=a.previous_custom_category_id,
      category_corrected_by_ai=false,version=version+1,updated_at=now()
      where id=p_expense_id and created_by=v_uid and refunded_at is null and category_corrected_by_ai and a.previous_category is not null
      returning * into e;
    if not found then return false; end if;
    insert into public.activity_event(
      audience_user_id,kind,actor_id,expense_id,expense_title,category,previous_category_label,category_label,
      affected_share_minor,expense_total_minor,currency
    ) values (v_uid,'wallet_category_reverted',v_uid,e.id,coalesce(nullif(e.title,''),e.merchant,initcap(e.category::text)),
      e.category,a.category_label,a.previous_category_label,e.amount_minor,e.amount_minor,e.currency);
  end if;
  return true;
end $$;
