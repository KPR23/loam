-- Mark an expense as a merchant refund without deleting it. The row stays for
-- history (struck through in the app); it drops out of spend totals, confirmed
-- balances and awaiting-acceptance. Pairwise repayments stay as they are, so a
-- friend who already settled ends up owed by the buyer for their share.

alter table public.expense add column refunded_at timestamptz;

-- Activity: refunded / refund undone. Older app versions skip unknown kinds.
do $$ declare c record; begin
  for c in select conname from pg_constraint
    where conrelid='public.activity_event'::regclass and contype='c' and pg_get_constraintdef(oid) like '%kind%'
  loop execute format('alter table public.activity_event drop constraint %I',c.conname); end loop;
end $$;
alter table public.activity_event add constraint activity_event_kind_check check (kind in (
  'shared','accepted','rejected','edited','participant_removed','deleted','proposal_created','proposal_accepted',
  'proposal_rejected','auto_accepted','proposal_superseded','repayment_recorded','repayment_reversed','repayment_received',
  'wallet_title_corrected','wallet_merchant_corrected','refunded','refund_undone'
));

-- Confirmed obligations ignore refunded expenses. Repayments are unchanged, so
-- settling then refunding flips who owes whom.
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
$function$;

create or replace function public.awaiting_acceptance_snapshot()
returns table(person_id uuid,display_name text,currency text,amount_minor bigint,expense_count integer)
language sql stable security definer set search_path='' as $$
  select s.user_id,coalesce(p.display_name,'Connected person'),e.currency,sum(s.amount_minor)::bigint,count(*)::integer
  from public.expense e
  join public.expense_share s on s.expense_id=e.id
  join public.expense_share payer on payer.expense_id=e.id and payer.user_id=e.paid_by
  join public.profile p on p.id=s.user_id
  where public.current_account_is_active() and e.refunded_at is null and e.paid_by=auth.uid() and s.user_id<>e.paid_by
    and payer.status='accepted' and s.status='pending' and s.amount_minor>0
  group by s.user_id,p.display_name,e.currency
$$;

-- History still lists the purchase; is_refunded tells the app to strike it and
-- label it Refunded (older clients ignore the new column).
drop function if exists public.balance_history(uuid);
create function public.balance_history(p_person_id uuid)
returns table(id uuid,kind text,title text,amount_minor integer,occurred_at timestamptz,status public.expense_share_status,currency text,category text,payer_status public.expense_share_status,is_refunded boolean)
language sql stable security definer set search_path='' as $$
  select h.id,h.kind,h.title,h.amount_minor,h.occurred_at,h.status,h.currency,h.category,h.payer_status,h.is_refunded
  from (
    select e.id,'purchase' as kind,coalesce(nullif(e.title,''),e.merchant,e.category::text) as title,
           case when e.paid_by=auth.uid() then s.amount_minor else -s.amount_minor end as amount_minor,
           e.spent_at::timestamptz as occurred_at,s.status,e.currency,e.category::text as category,payer.status as payer_status,
           (e.refunded_at is not null) as is_refunded,
           e.created_at as recorded_at
    from public.expense e join public.expense_share s on s.expense_id=e.id
      left join public.expense_share payer on payer.expense_id=e.id and payer.user_id=e.paid_by
    where public.current_account_is_active()
      and ((e.paid_by=auth.uid() and s.user_id=p_person_id) or (e.paid_by=p_person_id and s.user_id=auth.uid()))
    union all
    select r.id,case when r.reversed_at is null then 'repayment' else 'reversal' end,
           coalesce(r.note,'Repayment'),case when r.to_user=auth.uid() then -r.amount_minor else r.amount_minor end,
           r.paid_at::timestamptz,null,r.currency,null,null,false,r.created_at
    from public.repayment r
    where public.current_account_is_active()
      and ((r.from_user=auth.uid() and r.to_user=p_person_id) or (r.to_user=auth.uid() and r.from_user=p_person_id))
  ) h
  order by h.occurred_at desc,h.recorded_at desc
$$;
revoke all on function public.balance_history(uuid) from public,anon,authenticated;
grant execute on function public.balance_history(uuid) to authenticated;

-- Creator or payer toggles refund (payer is who received the merchant money back).
-- Shared expenses notify every participant; personal ones still write history for
-- the actor. Edits stay blocked while refunded.
create function public.mark_expense_refunded(p_expense_id uuid, p_refunded boolean, p_expected_version bigint)
returns uuid
language plpgsql security definer set search_path='' as $$
declare
  e public.expense;
  v_uid uuid := auth.uid();
  v_shares jsonb;
  v_kind text;
begin
  if v_uid is null or not public.current_account_is_active() then raise exception 'Not authenticated'; end if;
  if p_expense_id is null then raise exception 'Expense not found'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_expense_id::text,5));
  select * into e from public.expense where id=p_expense_id for update;
  if not found or (e.created_by<>v_uid and e.paid_by<>v_uid) then raise exception 'Expense not found'; end if;
  if p_expected_version is distinct from e.version then raise exception 'Expense changed. Refresh and try again.'; end if;
  if p_refunded and e.refunded_at is not null then return e.id; end if;
  if not p_refunded and e.refunded_at is null then return e.id; end if;

  update public.expense
  set refunded_at = case when p_refunded then now() else null end,
      version = version + 1,
      updated_at = now()
  where id = e.id
  returning * into e;

  if p_refunded then
    update public.expense_edit_proposal
    set status='withdrawn', responded_at=now()
    where expense_id=e.id and status='pending';
  end if;

  v_shares := private.expense_shares(e.id);
  v_kind := case when p_refunded then 'refunded' else 'refund_undone' end;
  -- Solo expenses still get a history row for the creator.
  if jsonb_array_length(v_shares) < 2 then
    insert into public.activity_event(
      audience_user_id,kind,actor_id,expense_id,expense_title,category,
      affected_share_minor,expense_total_minor,currency
    ) values (
      v_uid,v_kind,v_uid,e.id,
      coalesce(nullif(e.title,''),e.merchant,initcap(e.category::text)),
      e.category,e.amount_minor,e.amount_minor,e.currency
    );
  else
    perform private.log_expense_event(v_kind,e,v_shares,v_uid);
  end if;
  return e.id;
end $$;
revoke all on function public.mark_expense_refunded(uuid,boolean,bigint) from public,anon,authenticated;
grant execute on function public.mark_expense_refunded(uuid,boolean,bigint) to authenticated;

-- Editing a refunded expense would re-open obligations under a refund flag;
-- undo the refund first.
create or replace function private.save_expense_as(p_uid uuid,p_expense jsonb,p_expected_version bigint,p_accepted_user uuid default null)
returns uuid language plpgsql set search_path='' as $$
declare e public.expense; old_e public.expense; old_shares jsonb; s jsonb; v_id uuid:=(p_expense->>'id')::uuid;
  v_status public.expense_share_status; v_trust boolean; v_forced boolean; v_keep boolean;
  v_recurring uuid:=(p_expense->>'recurring_id')::uuid; v_user uuid; v_sets_merchant boolean:=p_expense ? 'merchant';
begin
  if v_id is null then raise exception 'Expense ID is required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_id::text,5));
  select * into old_e from public.expense where id=v_id for update;
  if found then
    if old_e.created_by<>p_uid then raise exception 'Expense not found'; end if;
    if p_expected_version is null or p_expected_version<>old_e.version then raise exception 'Expense changed. Refresh and try again.'; end if;
    if old_e.refunded_at is not null then raise exception 'Expense is refunded'; end if;
  elsif p_expected_version is not null then raise exception 'Expense not found'; end if;
  perform private.validate_expense_payload(p_uid,(p_expense->>'paid_by')::uuid,(p_expense->>'amount_minor')::integer,p_expense->>'currency',p_expense->'shares');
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
    insert into public.expense_share as cur(expense_id,user_id,amount_minor,status,responded_at,accepted_via_trust)
      values(v_id,v_user,(s->>'amount_minor')::integer,v_status,case when v_status='accepted' then now() end,v_trust)
    on conflict(expense_id,user_id) do update set amount_minor=excluded.amount_minor,
      status=case when not v_forced and v_keep and cur.amount_minor=excluded.amount_minor then cur.status else excluded.status end,
      responded_at=case when not v_forced and v_keep and cur.amount_minor=excluded.amount_minor then cur.responded_at else excluded.responded_at end,
      accepted_via_trust=case when not v_forced and v_keep and cur.amount_minor=excluded.amount_minor then cur.accepted_via_trust else excluded.accepted_via_trust end;
  end loop;
  perform private.assert_expense_integrity(v_id);
  update public.expense_edit_proposal set status='withdrawn',responded_at=now() where expense_id=v_id and status='pending';
  if p_accepted_user is null then
    perform private.log_expense_event(case when old_e.id is null then 'shared' else 'edited' end,e,private.expense_shares(v_id),p_uid);
  else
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
  perform private.validate_expense_payload(e.created_by,(p_proposal->>'paid_by')::uuid,(p_proposal->>'amount_minor')::integer,e.currency,p_proposal->'shares');
  update public.expense_edit_proposal set status='withdrawn',responded_at=now() where expense_id=e.id and proposed_by=v_uid and status='pending';
  insert into public.expense_edit_proposal(expense_id,proposed_by,base_version,currency,amount_minor,category,title,merchant,note,location,spent_at,paid_by,shares,message,clears_custom_category)
  values(e.id,v_uid,e.version,e.currency,(p_proposal->>'amount_minor')::integer,(p_proposal->>'category')::public.expense_category,
    p_proposal->>'title',case when p_proposal ? 'merchant' then private.payload_merchant(p_proposal) else e.merchant end,
    p_proposal->>'note',nullif(p_proposal->'location','null'::jsonb),(p_proposal->>'spent_at')::date,
    (p_proposal->>'paid_by')::uuid,p_proposal->'shares',p_proposal->>'message',
    coalesce((p_proposal->>'clears_custom_category')::boolean,false) and e.custom_category_id is not null and p_proposal->>'category'='other')
  returning id into v_id;
  perform private.log_expense_event('proposal_created',e,private.expense_shares(e.id),v_uid,array[v_uid,e.created_by]);
  return v_id;
end $$;

notify pgrst,'reload schema';
