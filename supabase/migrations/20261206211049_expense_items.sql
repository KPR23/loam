-- An expense can list what it was made of, like a receipt: items with a name and
-- an amount, each split equally among the people it is assigned to. What no item
-- covers is the expense's "unlisted" remainder, which the app splits like an item
-- but which isn't stored: it is the total minus the items.
--
-- expense_share stays the source of truth for balances. The app computes the
-- shares from the items and sends both, so an older app version, which knows
-- nothing about items, still shows a correct split.
--
-- Additive only. A payload without an items key (an older app version) keeps the
-- current items, unless it changes the amount or the shares: they would no longer
-- add up to what the items say, so the items go. The server checks the items
-- themselves (assignees are participants, the sum fits the amount), not that the
-- shares follow from them; that is the app's job, as it is for percentages.
--
-- Receipt scanning will fill the same rows, so an item says where it came from
-- (source) and may carry a quantity.

create table public.expense_item(
  id uuid primary key default gen_random_uuid(),
  expense_id uuid not null references public.expense(id) on delete cascade,
  position integer not null check(position>=0),
  name text not null check(char_length(name) between 1 and 200),
  amount_minor integer not null check(amount_minor>=0),
  -- Null means everyone in the expense, so adding a person to it includes them.
  assignee_ids uuid[] check(assignee_ids is null or cardinality(assignee_ids)>0),
  quantity numeric check(quantity is null or quantity>0),
  source text not null default 'manual' check(source in ('manual','scan')),
  created_at timestamptz not null default now(),
  unique(expense_id,position)
);
alter table public.expense_item enable row level security;
revoke all on public.expense_item from public,anon,authenticated;
grant select on public.expense_item to authenticated;
-- Whoever can read an expense's shares can read what it was made of. Writes only go through save_expense_as.
create policy item_read on public.expense_item for select to authenticated using (private.can_read_expense_shares(expense_id));

alter table public.expense_edit_proposal add column items jsonb,
  add constraint proposal_items_array check(items is null or jsonb_typeof(items)='array');

create function private.validate_expense_items(p_items jsonb,p_amount integer,p_shares jsonb) returns void
language plpgsql set search_path='' as $$
declare v_users uuid[]; v_sum bigint;
begin
  if jsonb_typeof(p_items)<>'array' then raise exception 'Invalid items'; end if;
  if jsonb_array_length(p_items)>100 then raise exception 'An expense can have at most 100 items'; end if;
  if exists(select 1 from jsonb_array_elements(p_items) i where jsonb_typeof(i)<>'object'
    or coalesce(jsonb_typeof(i->'name'),'')<>'string' or coalesce(char_length(btrim(i->>'name')),0) not between 1 and 200
    or coalesce(jsonb_typeof(i->'amount_minor'),'')<>'number' or coalesce(i->>'amount_minor','') !~ '^[0-9]{1,10}$'
    or coalesce(jsonb_typeof(i->'assignee_ids'),'null') not in ('array','null')
    or coalesce(jsonb_typeof(i->'quantity'),'null') not in ('number','null')
    or coalesce(i->>'source','manual') not in ('manual','scan')
    or (case when jsonb_typeof(i->'quantity')='number' then (i->>'quantity')::numeric<=0 else false end))
    then raise exception 'Invalid items'; end if;
  select array_agg((s->>'user_id')::uuid) into v_users from jsonb_array_elements(p_shares) s;
  if exists(select 1 from jsonb_array_elements(p_items) i,
      jsonb_array_elements_text(case when jsonb_typeof(i->'assignee_ids')='array' then i->'assignee_ids' else '[]'::jsonb end) a
    where a is null or not a::uuid=any(v_users)) then raise exception 'Item assignees must be participants'; end if;
  select coalesce(sum((i->>'amount_minor')::bigint),0) into v_sum from jsonb_array_elements(p_items) i;
  if v_sum>p_amount then raise exception 'Items add up to more than the expense total'; end if;
end $$;
revoke all on function private.validate_expense_items(jsonb,integer,jsonb) from public,anon,authenticated;

-- Replaces an expense's items with already validated ones, in the order given.
create function private.replace_expense_items(p_expense_id uuid,p_items jsonb) returns void
language plpgsql set search_path='' as $$
begin
  delete from public.expense_item where expense_id=p_expense_id;
  insert into public.expense_item(id,expense_id,position,name,amount_minor,assignee_ids,quantity,source)
  select gen_random_uuid(),p_expense_id,(i.ordinality-1)::integer,btrim(i.value->>'name'),
    (i.value->>'amount_minor')::integer,
    case when jsonb_typeof(i.value->'assignee_ids')='array' and jsonb_array_length(i.value->'assignee_ids')>0
      then array(select a::uuid from jsonb_array_elements_text(i.value->'assignee_ids') a) end,
    case when jsonb_typeof(i.value->'quantity')='number' then (i.value->>'quantity')::numeric end,
    coalesce(i.value->>'source','manual')
  from jsonb_array_elements(p_items) with ordinality as i(value,ordinality);
end $$;
revoke all on function private.replace_expense_items(uuid,jsonb) from public,anon,authenticated;

-- Unchanged from 20261206161600 except for the items.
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
    perform private.log_expense_event('participant_removed',old_e,old_shares,p_uid,
      array(select (x->>'user_id')::uuid from jsonb_array_elements(old_shares) x where not exists(
        select 1 from public.expense_share where expense_id=v_id and user_id=(x->>'user_id')::uuid)));
  end if;
  return v_id;
end $$;

-- Unchanged from 20261206161600 except for the items, which a proposal without the key leaves as they are.
create or replace function public.create_expense_edit_proposal(p_expense_id uuid,p_expected_version bigint,p_proposal jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare e public.expense; v_id uuid; v_uid uuid:=auth.uid();
begin
  if not public.current_account_is_active() then raise exception 'Not authenticated'; end if;
  select * into e from public.expense where id=p_expense_id for update;
  if not found or e.created_by=v_uid or not exists(select 1 from public.expense_share where expense_id=e.id and user_id=v_uid)
    then raise exception 'Expense not found'; end if;
  if p_expected_version is distinct from e.version then raise exception 'Expense changed. Refresh and try again.'; end if;
  perform private.validate_expense_payload(e.created_by,(p_proposal->>'paid_by')::uuid,(p_proposal->>'amount_minor')::integer,e.currency,p_proposal->'shares');
  if jsonb_typeof(p_proposal->'items')='array' then
    perform private.validate_expense_items(p_proposal->'items',(p_proposal->>'amount_minor')::integer,p_proposal->'shares');
  end if;
  update public.expense_edit_proposal set status='withdrawn',responded_at=now() where expense_id=e.id and proposed_by=v_uid and status='pending';
  insert into public.expense_edit_proposal(expense_id,proposed_by,base_version,currency,amount_minor,category,title,merchant,note,location,spent_at,paid_by,shares,items,message,clears_custom_category)
  values(e.id,v_uid,e.version,e.currency,(p_proposal->>'amount_minor')::integer,(p_proposal->>'category')::public.expense_category,
    p_proposal->>'title',case when p_proposal ? 'merchant' then private.payload_merchant(p_proposal) else e.merchant end,
    p_proposal->>'note',nullif(p_proposal->'location','null'::jsonb),(p_proposal->>'spent_at')::date,
    (p_proposal->>'paid_by')::uuid,p_proposal->'shares',case when jsonb_typeof(p_proposal->'items')='array' then p_proposal->'items' end,p_proposal->>'message',
    coalesce((p_proposal->>'clears_custom_category')::boolean,false) and e.custom_category_id is not null and p_proposal->>'category'='other')
  returning id into v_id;
  perform private.log_expense_event('proposal_created',e,private.expense_shares(e.id),v_uid,array[v_uid,e.created_by]);
  return v_id;
end $$;

notify pgrst,'reload schema';
