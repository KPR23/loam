-- Expenses with someone who was removed from friends:
-- * Editing one failed with "Participant unavailable", even for the title. People already on the
--   expense may now stay on it while their share, the payer and the currency don't change. If they
--   paid, nobody else's share may change either, as those are what they are owed. Someone
--   without an account may stay whatever the edit, as their share never waits for an answer.
-- * Deleting, refunding or editing one brought back a balance with a removed person without an
--   account, though removing them had settled it. Their owner no longer has a balance with them.
--   Real accounts keep theirs: both sides see it and can settle it.

create function private.validate_expense_payload(p_owner uuid,p_paid_by uuid,p_amount integer,p_currency text,p_shares jsonb,p_expense_id uuid)
returns void language plpgsql set search_path='' as $$
declare v_ids uuid[]; v_sum bigint; v_kept uuid[];
begin
  if p_owner is null or p_paid_by is null or p_amount is null or p_amount<=0
     or p_currency is null or p_currency not in ('PLN','EUR','USD') then raise exception 'Invalid expense'; end if;
  if p_shares is null or jsonb_typeof(p_shares)<>'array' then raise exception 'Invalid shares'; end if;
  if jsonb_array_length(p_shares) not between 1 and 9 then raise exception 'Choose between 1 and 9 participants'; end if;
  if exists(select 1 from jsonb_array_elements(p_shares) s where jsonb_typeof(s)<>'object'
    or s->>'user_id' is null or s->>'amount_minor' is null
    or jsonb_typeof(s->'amount_minor')<>'number' or (s->>'amount_minor') !~ '^[0-9]+$') then raise exception 'Invalid shares'; end if;
  select array_agg((s->>'user_id')::uuid),sum((s->>'amount_minor')::bigint) into v_ids,v_sum from jsonb_array_elements(p_shares) s;
  if v_sum<>p_amount or cardinality(v_ids)<>(select count(distinct x) from unnest(v_ids) x)
     or not p_owner=any(v_ids) or not p_paid_by=any(v_ids) then raise exception 'Invalid payer, participants or total'; end if;
  select coalesce(array_agg(s.user_id),'{}') into v_kept
  from public.expense e join public.expense_share s on s.expense_id=e.id join public.profile p on p.id=s.user_id
  where e.id=p_expense_id and (p.managed_by=p_owner
    or (e.paid_by=p_paid_by and e.currency=p_currency and exists(select 1 from jsonb_array_elements(p_shares) x
        where (x->>'user_id')::uuid=s.user_id and (x->>'amount_minor')::bigint=s.amount_minor)
      and (s.user_id<>e.paid_by or (e.amount_minor=p_amount and not exists(select 1 from public.expense_share o
        where o.expense_id=e.id and not exists(select 1 from jsonb_array_elements(p_shares) x
          where (x->>'user_id')::uuid=o.user_id and (x->>'amount_minor')::bigint=o.amount_minor))))));
  if exists(select 1 from unnest(v_ids) u where not u=any(v_kept) and not exists(select 1 from public.profile p where p.id=u and p.deleted_at is null))
    then raise exception 'Participant unavailable'; end if;
  if exists(select 1 from unnest(v_ids) u where u<>p_owner and not u=any(v_kept) and not exists(
    select 1 from public.user_connection c where c.accepted_at is not null
      and ((c.user_a=p_owner and c.user_b=u) or (c.user_b=p_owner and c.user_a=u))))
    then raise exception 'Every participant must be connected to the creator'; end if;
end $$;

create or replace function private.validate_expense_payload(p_owner uuid,p_paid_by uuid,p_amount integer,p_currency text,p_shares jsonb)
returns void language sql set search_path='' as $$
  select private.validate_expense_payload(p_owner,p_paid_by,p_amount,p_currency,p_shares,null)
$$;
revoke all on function private.validate_expense_payload(uuid,uuid,integer,text,jsonb,uuid) from public,anon,authenticated;
revoke all on function private.validate_expense_payload(uuid,uuid,integer,text,jsonb) from public,anon,authenticated;

-- Unchanged from 20261218151214 except that validation knows which expense is edited, and accepting
-- a suggestion from someone no longer connected keeps their own answer to their share.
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
  perform private.validate_expense_payload(p_uid,(p_expense->>'paid_by')::uuid,(p_expense->>'amount_minor')::integer,p_expense->>'currency',p_expense->'shares',v_id);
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
    v_forced:=v_user=p_uid or (v_user is not distinct from p_accepted_user and exists(select 1 from public.user_connection c
      where c.accepted_at is not null and ((c.user_a=p_uid and c.user_b=v_user) or (c.user_b=p_uid and c.user_a=v_user))));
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

-- Unchanged from 20261206211053 except that validation knows which expense is edited.
create or replace function public.create_expense_edit_proposal(p_expense_id uuid,p_expected_version bigint,p_proposal jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare e public.expense; v_id uuid; v_uid uuid:=auth.uid();
begin
  if not public.current_account_is_active() then raise exception 'Not authenticated'; end if;
  select * into e from public.expense where id=p_expense_id for update;
  if not found or e.created_by=v_uid or not exists(select 1 from public.expense_share where expense_id=e.id and user_id=v_uid)
    then raise exception 'Expense not found'; end if;
  if e.refunded_at is not null then raise exception 'Expense is refunded'; end if;
  if p_expected_version is distinct from e.version then raise exception 'Expense changed. Refresh and try again.'; end if;
  perform private.validate_expense_payload(e.created_by,(p_proposal->>'paid_by')::uuid,(p_proposal->>'amount_minor')::integer,e.currency,p_proposal->'shares',e.id);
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

-- Unchanged from 20261010160100 except that a removed person without an account still accepts.
create or replace function private.auto_accept_share() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if new.status='pending'
     and (tg_op='INSERT' or new.status is distinct from old.status or new.amount_minor is distinct from old.amount_minor)
     and exists(select 1 from public.profile where id=new.user_id and auto_accept_expenses and (deleted_at is null or managed_by is not null))
  then
    new.status:='accepted';
    new.responded_at:=now();
    new.accepted_via_trust:=true;
  end if;
  return new;
end $$;

-- Unchanged from 20261206190000 except for removed people without an account.
create or replace function public.balance_snapshot()
returns table(person_id uuid, display_name text, currency text, amount_minor bigint)
language sql
stable security definer
set search_path = ''
as $function$
  with obligations as (
    select case when e.paid_by = auth.uid() then s.user_id else e.paid_by end as other_id, e.currency,
      case when e.paid_by = auth.uid() then s.amount_minor else -s.amount_minor end as delta
    from public.expense e join public.expense_share s on s.expense_id = e.id
      join public.expense_share payer on payer.expense_id = e.id and payer.user_id = e.paid_by
    where public.current_account_is_active() and e.refunded_at is null
      and s.user_id <> e.paid_by and (e.paid_by = auth.uid() or s.user_id = auth.uid())
      and s.status = 'accepted' and payer.status = 'accepted'
  ), payments as (
    select case when r.to_user = auth.uid() then r.from_user else r.to_user end as other_id, r.currency,
      case when r.to_user = auth.uid() then -r.amount_minor else r.amount_minor end as delta
    from public.repayment r where public.current_account_is_active() and auth.uid() in (r.from_user, r.to_user) and r.reversed_at is null
  ), net as (select other_id, currency, sum(delta)::bigint as amount_minor from (select * from obligations union all select * from payments) x group by other_id, currency)
  select n.other_id, coalesce(p.display_name, 'Connected person'), n.currency, n.amount_minor from net n join public.profile p on p.id = n.other_id where n.amount_minor <> 0
    and (p.deleted_at is null or p.managed_by is distinct from auth.uid())
$function$;

notify pgrst,'reload schema';
