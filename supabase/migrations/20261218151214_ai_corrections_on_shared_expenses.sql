-- 1. Apple Intelligence now also corrects the title and category of a shared expense. The title is one
--    field for everybody, so the correction shows to everyone who sees the expense; a category is
--    personal, so each person's own category is still chosen on their own device. The history of the
--    payer records the correction as before.
-- 2. Undoing an Apple Intelligence change is recorded in the history.
-- 3. An edit records what changed (title, merchant, amount, category, date, note, payer, split) so the
--    history can show it.
--
-- Additive only: older app versions never read the new column and skip the new event kinds.

alter table public.activity_event add column changes jsonb;

alter table public.activity_event drop constraint if exists activity_event_kind_check;
alter table public.activity_event add constraint activity_event_kind_check check (kind in (
  'shared','accepted','rejected','edited','participant_removed','deleted','proposal_created','proposal_accepted',
  'proposal_rejected','auto_accepted','proposal_superseded','repayment_recorded','repayment_reversed','repayment_received',
  'wallet_title_corrected','wallet_merchant_corrected','wallet_category_corrected','refunded','refund_undone',
  'share_category_changed','wallet_merchant_reverted','wallet_category_reverted'
));

-- History-only events must not mark the person's earlier unread notifications as read.
create or replace function private.mark_replaced_activity_read() returns trigger
language plpgsql set search_path='' as $$
begin
  if new.kind in ('share_category_changed','wallet_merchant_reverted','wallet_category_reverted',
    'wallet_merchant_corrected','wallet_category_corrected') then return null; end if;
  update public.activity_event set read_at=now()
  where audience_user_id=new.audience_user_id and id<>new.id and read_at is null
    and (expense_id=new.expense_id or repayment_id=new.repayment_id)
    and occurred_at<=new.occurred_at;
  return null;
end $$;

-- Unchanged from 20261206201000 except that a shared expense can be corrected too, and that an edit which
-- left the merchant alone (splitting it right after paying) no longer stops the correction.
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
    and target.merchant=p_original_merchant and target.recurring_id is null
    and target.refunded_at is null
    and not exists(select 1 from public.activity_event h where h.expense_id=target.id and h.kind='wallet_merchant_corrected')
  returning target.* into e;
  if not found then return false; end if;

  insert into public.activity_event(
    audience_user_id,kind,actor_id,expense_id,expense_title,previous_expense_title,used_apple_intelligence,
    category,affected_share_minor,expense_total_minor,currency
  ) values (v_uid,'wallet_merchant_corrected',v_uid,e.id,e.merchant,p_original_merchant,e.merchant_corrected_by_ai,
    e.category,e.amount_minor,e.amount_minor,e.currency);
  return true;
end $$;

-- Unchanged from 20261206201000 except that a shared expense can be corrected too, and that an edit which
-- left the category alone no longer stops the correction.
create or replace function private.correct_wallet_category(p_expense_id uuid,p_user_id uuid,p_original text,p_category text,p_used_apple_intelligence boolean)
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
    and target.recurring_id is null and target.refunded_at is null
    and target.category=v_old and target.custom_category_id is not distinct from v_old_custom
    and not exists(select 1 from public.activity_event h where h.expense_id=target.id and h.kind='wallet_category_corrected')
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

-- Unchanged from 20261206201000 except that it records the undo in the history: the title or category
-- Apple Intelligence chose is the "previous" one and the restored one is the current.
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
      where id=p_expense_id and created_by=v_uid and merchant_corrected_by_ai and merchant=a.expense_title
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
      where id=p_expense_id and created_by=v_uid and category_corrected_by_ai and a.previous_category is not null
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

-- What an edit changed, as [{"field":"amount","from":1000,"to":1200}, ...]. A category is personal to the payer, so it is not listed. A split entry lists
-- {"user_id","amount_minor"} for each person; the history looks the names up when it is read.
create function private.expense_changes(o public.expense,n public.expense,old_shares jsonb,new_shares jsonb)
returns jsonb language plpgsql stable set search_path='' as $$
declare r jsonb:='[]'::jsonb;
begin
  if o.title is distinct from n.title then r:=r||jsonb_build_array(jsonb_build_object('field','title','from',o.title,'to',n.title)); end if;
  if o.merchant is distinct from n.merchant then r:=r||jsonb_build_array(jsonb_build_object('field','merchant','from',o.merchant,'to',n.merchant)); end if;
  if o.amount_minor<>n.amount_minor or o.currency<>n.currency then
    r:=r||jsonb_build_array(jsonb_build_object('field','amount','from',o.amount_minor,'to',n.amount_minor,'from_currency',o.currency,'to_currency',n.currency));
  end if;
  if o.spent_at<>n.spent_at then r:=r||jsonb_build_array(jsonb_build_object('field','date','from',o.spent_at,'to',n.spent_at)); end if;
  if o.note is distinct from n.note then r:=r||jsonb_build_array(jsonb_build_object('field','note','from',o.note,'to',n.note)); end if;
  if o.paid_by<>n.paid_by then r:=r||jsonb_build_array(jsonb_build_object('field','payer','from',o.paid_by,'to',n.paid_by)); end if;
  if old_shares is distinct from new_shares then
    r:=r||jsonb_build_array(jsonb_build_object('field','split','from',old_shares,'to',new_shares,'from_currency',o.currency,'to_currency',n.currency));
  end if;
  return r;
end $$;
revoke all on function private.expense_changes(public.expense,public.expense,jsonb,jsonb) from public,anon,authenticated;

-- Names in the history are resolved when it is read, so a renamed person shows under the new name.
create function private.resolve_change_names(p_changes jsonb) returns jsonb
language sql stable security definer set search_path='' as $$
  select case when p_changes is null then null else coalesce((
    select jsonb_agg(
      case c->>'field'
        when 'payer' then jsonb_build_object('field','payer',
          'from',public.activity_name((c->>'from')::uuid),'to',public.activity_name((c->>'to')::uuid))
        when 'split' then jsonb_build_object('field','split',
          'from',(select coalesce(jsonb_agg(jsonb_build_object('name',public.activity_name((x->>'user_id')::uuid),'amount_minor',x->'amount_minor')),'[]'::jsonb) from jsonb_array_elements(c->'from') x),
          'to',(select coalesce(jsonb_agg(jsonb_build_object('name',public.activity_name((x->>'user_id')::uuid),'amount_minor',x->'amount_minor')),'[]'::jsonb) from jsonb_array_elements(c->'to') x))
        else c end
      order by o)
    from jsonb_array_elements(p_changes) with ordinality t(c,o)),'[]'::jsonb) end
$$;
revoke all on function private.resolve_change_names(jsonb) from public,anon,authenticated;

-- Unchanged from 20261206211053 except that an edit's changes are recorded on its history events.
create or replace function private.save_expense_as(p_uid uuid,p_expense jsonb,p_expected_version bigint,p_accepted_user uuid default null)
returns uuid language plpgsql set search_path='' as $$
declare e public.expense; old_e public.expense; old_shares jsonb; s jsonb; v_id uuid:=(p_expense->>'id')::uuid;
  v_status public.expense_share_status; v_trust boolean; v_forced boolean; v_keep boolean;
  v_recurring uuid:=(p_expense->>'recurring_id')::uuid; v_user uuid; v_sets_merchant boolean:=p_expense ? 'merchant';
  v_items jsonb:=p_expense->'items'; v_sets_items boolean;
begin
  if v_id is null then raise exception 'Expense ID is required'; end if;
  v_sets_items:=v_items is not null and jsonb_typeof(v_items)<>'null';
  -- Serialize creation retries for an ID, then lock the actual row for edits.
  perform pg_advisory_xact_lock(hashtextextended(v_id::text,5));
  select * into old_e from public.expense where id=v_id for update;
  if found then
    if old_e.created_by<>p_uid then raise exception 'Expense not found'; end if;
    if p_expected_version is null or p_expected_version<>old_e.version then raise exception 'Expense changed. Refresh and try again.'; end if;
    if old_e.refunded_at is not null then raise exception 'Expense is refunded'; end if;
  elsif p_expected_version is not null then raise exception 'Expense not found'; end if;
  perform private.validate_expense_payload(p_uid,(p_expense->>'paid_by')::uuid,(p_expense->>'amount_minor')::integer,p_expense->>'currency',p_expense->'shares');
  if v_sets_items then
    perform private.validate_expense_items(v_items,(p_expense->>'amount_minor')::integer,p_expense->'shares');
  end if;
  if v_recurring is not null and not exists(select 1 from public.recurring_rule where id=v_recurring and owner_user_id=p_uid)
    then raise exception 'Recurring rule not found'; end if;
  if p_expense->>'spent_at' is null then raise exception 'Date is required'; end if;
  old_shares:=private.expense_shares(v_id);
  v_keep:=old_e.id is not null and old_e.paid_by=(p_expense->>'paid_by')::uuid and old_e.currency=p_expense->>'currency';
  insert into public.expense(id,amount_minor,currency,category,title,merchant,note,location,spent_at,paid_by,created_by,recurring_id)
  values(v_id,(p_expense->>'amount_minor')::integer,p_expense->>'currency',(p_expense->>'category')::public.expense_category,
    p_expense->>'title',private.payload_merchant(p_expense),p_expense->>'note',nullif(p_expense->'location','null'::jsonb),
    (p_expense->>'spent_at')::date,(p_expense->>'paid_by')::uuid,p_uid,v_recurring)
  on conflict(id) do update set amount_minor=excluded.amount_minor,currency=excluded.currency,category=excluded.category,title=excluded.title,
    merchant=case when v_sets_merchant then excluded.merchant else public.expense.merchant end,
    note=excluded.note,location=excluded.location,spent_at=excluded.spent_at,paid_by=excluded.paid_by,recurring_id=excluded.recurring_id,
    version=public.expense.version+1,updated_at=now() returning * into e;
  delete from public.expense_share where expense_id=v_id and user_id not in
    (select (x->>'user_id')::uuid from jsonb_array_elements(p_expense->'shares') x);
  for s in select * from jsonb_array_elements(p_expense->'shares') loop
    v_user:=(s->>'user_id')::uuid;
    v_forced:=v_user=p_uid or v_user is not distinct from p_accepted_user;
    v_trust:=not v_forced and exists(select 1 from public.expense_share_trust where user_id=v_user and trusted_user_id=p_uid);
    v_status:=case when v_forced or v_trust then 'accepted'::public.expense_share_status else 'pending'::public.expense_share_status end;
    -- An unchanged obligation keeps the participant's own answer, including a
    -- rejection; trust only applies to new or changed amounts.
    insert into public.expense_share as cur(expense_id,user_id,amount_minor,status,responded_at,accepted_via_trust)
      values(v_id,v_user,(s->>'amount_minor')::integer,v_status,case when v_status='accepted' then now() end,v_trust)
    on conflict(expense_id,user_id) do update set amount_minor=excluded.amount_minor,
      status=case when not v_forced and v_keep and cur.amount_minor=excluded.amount_minor then cur.status else excluded.status end,
      responded_at=case when not v_forced and v_keep and cur.amount_minor=excluded.amount_minor then cur.responded_at else excluded.responded_at end,
      accepted_via_trust=case when not v_forced and v_keep and cur.amount_minor=excluded.amount_minor then cur.accepted_via_trust else excluded.accepted_via_trust end;
  end loop;
  perform private.assert_expense_integrity(v_id);
  if v_sets_items then
    perform private.replace_expense_items(v_id,v_items);
  elsif old_e.id is not null and (old_e.amount_minor<>e.amount_minor or private.expense_shares(v_id) is distinct from old_shares) then
    -- An older app version changed what the items were split into without knowing about them.
    delete from public.expense_item where expense_id=v_id;
  end if;
  update public.expense_edit_proposal set status='withdrawn',responded_at=now() where expense_id=v_id and status='pending';
  if p_accepted_user is null then
    perform private.log_expense_event(case when old_e.id is null then 'shared' else 'edited' end,e,private.expense_shares(v_id),p_uid);
  else
    -- The owner and proposer get the proposal_accepted event instead.
    perform private.log_expense_event('edited',e,private.expense_shares(v_id),p_uid,
      array(select user_id from public.expense_share where expense_id=v_id and user_id<>p_uid and user_id<>p_accepted_user));
  end if;
  if old_e.id is not null then
    update public.activity_event set changes=private.expense_changes(old_e,e,old_shares,private.expense_shares(v_id))
      where expense_id=v_id and kind='edited' and changes is null and occurred_at=now()
        -- The before-state is only for people who could already see the expense, not someone this edit added.
        and (audience_user_id=old_e.created_by
          or audience_user_id in (select (x->>'user_id')::uuid from jsonb_array_elements(old_shares) x));
    perform private.log_expense_event('participant_removed',old_e,old_shares,p_uid,
      array(select (x->>'user_id')::uuid from jsonb_array_elements(old_shares) x where not exists(
        select 1 from public.expense_share where expense_id=v_id and user_id=(x->>'user_id')::uuid)));
  end if;
  return v_id;
end $$;

drop function public.expense_activity(uuid);
create function public.expense_activity(p_expense_id uuid)
returns table(id uuid,audience_user_id uuid,occurred_at timestamptz,kind text,actor_id uuid,actor_name text,
  recipient_id uuid,recipient_name text,recipient_names text[],recipient_ids uuid[],expense_id uuid,repayment_id uuid,expense_title text,
  category public.expense_category,affected_share_minor integer,expense_total_minor integer,currency text,
  previous_expense_title text,used_apple_intelligence boolean,previous_category_label text,category_label text,changes jsonb)
language sql stable security definer set search_path='' as $$
  select a.id,a.audience_user_id,a.occurred_at,a.kind,a.actor_id,public.activity_name(a.actor_id),
    a.recipient_id,case when a.recipient_id is not null then public.activity_name(a.recipient_id) end,
    array(select public.activity_name(r.id) from unnest(a.recipient_ids) with ordinality r(id,n) order by r.n),
    a.recipient_ids,a.expense_id,a.repayment_id,a.expense_title,a.category,a.affected_share_minor,a.expense_total_minor,a.currency,
    a.previous_expense_title,a.used_apple_intelligence,a.previous_category_label,a.category_label,
    private.resolve_change_names(a.changes)
  from (select * from public.activity_event e
    where public.current_account_is_active() and e.audience_user_id=auth.uid() and e.expense_id=p_expense_id
    order by e.occurred_at desc,e.id desc limit 200) a
  order by a.occurred_at,a.id
$$;
revoke all on function public.expense_activity(uuid) from public,anon,authenticated;
grant execute on function public.expense_activity(uuid) to authenticated;

notify pgrst,'reload schema';
