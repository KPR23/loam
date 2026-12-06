-- An expense names where the money went (the merchant) apart from what it was
-- for (the title): "Zakupy" at "Biedronka". The app shows the title, then the
-- merchant, then the category name, so a title is optional when the merchant
-- says enough. Apple Pay payments fill the merchant and leave the title empty.
--
-- Additive only, so older app versions keep working: they never send a
-- merchant key, and a payload without one keeps the current merchant.

alter table public.expense add column merchant text,
  add column merchant_corrected_by_ai boolean not null default false,
  add constraint expense_merchant_bounds check(char_length(merchant)<=200);
alter table public.recurring_rule add column merchant text,
  add constraint recurring_merchant_bounds check(char_length(merchant)<=200);
alter table public.expense_edit_proposal add column merchant text,
  add constraint proposal_merchant_bounds check(char_length(merchant)<=200);

-- A blank merchant is no merchant.
create function private.payload_merchant(p_payload jsonb) returns text
language sql immutable set search_path='' as $$
  select nullif(btrim(p_payload->>'merchant'),'')
$$;
revoke all on function private.payload_merchant(jsonb) from public,anon,authenticated;

-- A manual change clears the AI label, like expense_clear_stale_title_attribution.
create function private.clear_stale_merchant_attribution()
returns trigger language plpgsql set search_path='' as $$
begin
  if new.merchant_corrected_by_ai=old.merchant_corrected_by_ai then
    new.merchant_corrected_by_ai:=false;
  end if;
  return new;
end $$;
revoke all on function private.clear_stale_merchant_attribution() from public,anon,authenticated;
create trigger expense_clear_stale_merchant_attribution before update of merchant on public.expense
  for each row when (new.merchant is distinct from old.merchant)
  execute function private.clear_stale_merchant_attribution();

-- Activity keeps the name the app shows: title, then merchant, then category.
create or replace function private.log_expense_event(p_kind text,p_expense public.expense,p_shares jsonb,p_actor uuid,
  p_audience uuid[] default null,p_recipient uuid default null)
returns void language plpgsql set search_path='' as $$
begin
  if jsonb_array_length(p_shares)<2 then return; end if;
  insert into public.activity_event(audience_user_id,kind,actor_id,recipient_id,recipient_ids,
    expense_id,expense_title,category,affected_share_minor,expense_total_minor,currency)
  select (s->>'user_id')::uuid,p_kind,p_actor,
    coalesce(p_recipient,case when p_actor<>p_expense.created_by then p_expense.created_by end),
    array(select (x->>'user_id')::uuid from jsonb_array_elements(p_shares) x where (x->>'user_id')::uuid<>p_actor),
    p_expense.id,coalesce(nullif(p_expense.title,''),p_expense.merchant,initcap(p_expense.category::text)),p_expense.category,
    (s->>'amount_minor')::integer,p_expense.amount_minor,p_expense.currency
  from jsonb_array_elements(p_shares) s where p_audience is null or (s->>'user_id')::uuid=any(p_audience);
end $$;

-- Unchanged from 20260925090100 except for the merchant, which a payload
-- without the key (an older app version) leaves as it is.
create or replace function private.save_expense_as(p_uid uuid,p_expense jsonb,p_expected_version bigint,p_accepted_user uuid default null)
returns uuid language plpgsql set search_path='' as $$
declare e public.expense; old_e public.expense; old_shares jsonb; s jsonb; v_id uuid:=(p_expense->>'id')::uuid;
  v_status public.expense_share_status; v_trust boolean; v_forced boolean; v_keep boolean;
  v_recurring uuid:=(p_expense->>'recurring_id')::uuid; v_user uuid; v_sets_merchant boolean:=p_expense ? 'merchant';
begin
  if v_id is null then raise exception 'Expense ID is required'; end if;
  -- Serialize creation retries for an ID, then lock the actual row for edits.
  perform pg_advisory_xact_lock(hashtextextended(v_id::text,5));
  select * into old_e from public.expense where id=v_id for update;
  if found then
    if old_e.created_by<>p_uid then raise exception 'Expense not found'; end if;
    if p_expected_version is null or p_expected_version<>old_e.version then raise exception 'Expense changed. Refresh and try again.'; end if;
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

-- Unchanged from 20261012085429 except for the merchant, kept when the key is missing.
create or replace function public.save_recurring_rule(p_rule jsonb,p_expected_version bigint default null) returns uuid
language plpgsql security definer set search_path='' as $$
declare r public.recurring_rule; v_id uuid:=(p_rule->>'id')::uuid; v_uid uuid:=auth.uid(); v_sets_merchant boolean:=p_rule ? 'merchant';
begin
  if not public.current_account_is_active() then raise exception 'Not authenticated'; end if;
  if v_id is null then raise exception 'Rule ID is required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_id::text,6));
  select * into r from public.recurring_rule where id=v_id for update;
  if found then
    if r.owner_user_id<>v_uid then raise exception 'Rule not found'; end if;
    if p_expected_version is distinct from r.version then raise exception 'Recurring rule changed. Refresh and try again.'; end if;
  elsif p_expected_version is not null then raise exception 'Rule not found'; end if;
  perform private.validate_expense_payload(v_uid,(p_rule->>'paid_by')::uuid,(p_rule->>'amount_minor')::integer,p_rule->>'currency',p_rule->'shares');
  insert into public.recurring_rule(id,owner_user_id,paid_by,shares,amount_minor,currency,category,title,merchant,note,location,interval_unit,interval_count,start_date,end_date,next_occurrence,skipped_dates,is_active)
  values(v_id,v_uid,(p_rule->>'paid_by')::uuid,p_rule->'shares',(p_rule->>'amount_minor')::integer,p_rule->>'currency',(p_rule->>'category')::public.expense_category,
    p_rule->>'title',private.payload_merchant(p_rule),p_rule->>'note',nullif(p_rule->'location','null'::jsonb),p_rule->>'interval_unit',(p_rule->>'interval_count')::integer,
    (p_rule->>'start_date')::date,(p_rule->>'end_date')::date,(p_rule->>'next_occurrence')::date,
    array(select value::date from jsonb_array_elements_text(coalesce(p_rule->'skipped_dates','[]'::jsonb))),coalesce((p_rule->>'is_active')::boolean,true))
  on conflict(id) do update set paid_by=excluded.paid_by,shares=excluded.shares,amount_minor=excluded.amount_minor,currency=excluded.currency,category=excluded.category,
    title=excluded.title,merchant=case when v_sets_merchant then excluded.merchant else public.recurring_rule.merchant end,
    note=excluded.note,location=excluded.location,interval_unit=excluded.interval_unit,interval_count=excluded.interval_count,
    start_date=excluded.start_date,end_date=excluded.end_date,next_occurrence=excluded.next_occurrence,skipped_dates=excluded.skipped_dates,is_active=excluded.is_active,version=public.recurring_rule.version+1;
  perform private.apply_custom_category(v_uid,p_rule,null,v_id);
  return v_id;
end $$;

-- Unchanged from 20260924200200 except that occurrences take the rule's merchant.
create or replace function private.materialize_recurring_rule(p_rule_id uuid,p_through date) returns integer
language plpgsql set search_path='' as $$
declare r public.recurring_rule; d date; k integer; steps integer:=0; created integer:=0; elapsed interval;
begin
  select * into r from public.recurring_rule where id=p_rule_id for update;
  if not found or not r.is_active or r.next_occurrence>p_through or r.next_occurrence>r.end_date then return 0; end if;
  -- Estimate the schedule index of next_occurrence, then step to the first
  -- scheduled date on or after it. A drifted next_occurrence snaps back.
  elapsed:=age(r.next_occurrence,r.start_date);
  k:=greatest(0,(case r.interval_unit when 'day' then r.next_occurrence-r.start_date when 'week' then (r.next_occurrence-r.start_date)/7
    when 'month' then (extract(year from elapsed)*12+extract(month from elapsed))::integer else extract(year from elapsed)::integer end)/r.interval_count-1);
  d:=private.recurring_occurrence(r.start_date,r.interval_unit,r.interval_count,k);
  while d<r.next_occurrence loop k:=k+1; d:=private.recurring_occurrence(r.start_date,r.interval_unit,r.interval_count,k); end loop;
  while d<=p_through and (r.end_date is null or d<=r.end_date) and steps<400 loop
    if not d=any(r.skipped_dates) and not exists(select 1 from public.expense where recurring_id=r.id and spent_at=d) then
      perform private.save_expense_as(r.owner_user_id,jsonb_build_object('id',gen_random_uuid(),'recurring_id',r.id,'spent_at',d,
        'amount_minor',r.amount_minor,'currency',r.currency,'category',r.category,'title',r.title,'merchant',r.merchant,'note',r.note,'location',r.location,
        'paid_by',r.paid_by,'shares',r.shares),null);
      created:=created+1;
    end if;
    k:=k+1; d:=private.recurring_occurrence(r.start_date,r.interval_unit,r.interval_count,k); steps:=steps+1;
  end loop;
  -- Only a moved schedule is an edit the owner's app has to reload.
  update public.recurring_rule set next_occurrence=d,version=version+(d<>r.next_occurrence)::integer where id=r.id;
  return created;
end $$;

-- Unchanged from 20261012085429 except for the merchant. A proposal without
-- the key (an older app version) carries the expense's current merchant, so
-- accepting it, which needs the same expense version, leaves the merchant as it is.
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

-- Apple Pay cleans the merchant name after saving, like correct_wallet_title
-- (kept for older app versions) does for the title. History records it as its
-- own kind, which older versions skip like any kind they don't know.
alter table public.activity_event drop constraint activity_event_kind_check;
alter table public.activity_event add constraint activity_event_kind_check check (kind in (
  'shared','accepted','rejected','edited','participant_removed','deleted','proposal_created','proposal_accepted',
  'proposal_rejected','auto_accepted','proposal_superseded','repayment_recorded','repayment_reversed','repayment_received',
  'wallet_title_corrected','wallet_merchant_corrected'
));

create function private.correct_wallet_merchant(p_expense_id uuid,p_user_id uuid,p_original_merchant text,p_merchant text,p_used_apple_intelligence boolean)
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
    version=target.version+1, updated_at=now()
  where target.id=p_expense_id and target.created_by=v_uid and target.paid_by=v_uid
    and target.version=1 and target.merchant=p_original_merchant and target.recurring_id is null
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
revoke all on function private.correct_wallet_merchant(uuid,uuid,text,text,boolean) from public,anon,authenticated;

create function public.correct_wallet_merchant(p_expense_id uuid,p_user_id uuid,p_original_merchant text,p_merchant text,p_used_apple_intelligence boolean default false)
returns boolean language sql security definer set search_path='' as $$
  select private.correct_wallet_merchant(p_expense_id,p_user_id,p_original_merchant,p_merchant,p_used_apple_intelligence)
$$;
revoke all on function public.correct_wallet_merchant(uuid,uuid,text,text,boolean) from public,anon,authenticated;
grant execute on function public.correct_wallet_merchant(uuid,uuid,text,text,boolean) to authenticated;

-- Search also matches the merchant. Unchanged from 20261019071502 otherwise.
create index expense_merchant_trgm_idx on public.expense using gin (merchant extensions.gin_trgm_ops) where merchant is not null;

create or replace function public.search_expenses(p_query text, p_limit integer default 50)
returns setof uuid
language sql stable security invoker set search_path='' as $$
  with q as (
    select '%' || replace(replace(replace(btrim(left(p_query, 100)), '\', '\\'), '%', '\%'), '_', '\_') || '%' as pattern,
           char_length(btrim(left(p_query, 100))) as len
  )
  select e.id
  from public.expense e, q
  where q.len >= 2
    and (select auth.uid()) is not null
    and public.current_account_is_active()
    and (e.title ilike q.pattern or e.merchant ilike q.pattern or e.note ilike q.pattern or e.location->>'name' ilike q.pattern)
    and (e.created_by = (select auth.uid())
      or exists (select 1 from public.expense_share s
                 where s.expense_id = e.id and s.user_id = (select auth.uid()) and s.status <> 'rejected'))
  order by e.spent_at desc, e.created_at desc, e.id desc
  limit greatest(1, least(coalesce(p_limit, 50), 100))
$$;

-- Balance history names a purchase the same way, so a blank title also falls back now.
-- Unchanged from 20261016101334 otherwise.
create or replace function public.balance_history(p_person_id uuid)
returns table(id uuid,kind text,title text,amount_minor integer,occurred_at timestamptz,status public.expense_share_status,currency text,category text,payer_status public.expense_share_status)
language sql stable security definer set search_path='' as $$
  select h.id,h.kind,h.title,h.amount_minor,h.occurred_at,h.status,h.currency,h.category,h.payer_status
  from (
    select e.id,'purchase' as kind,coalesce(nullif(e.title,''),e.merchant,e.category::text) as title,
           case when e.paid_by=auth.uid() then s.amount_minor else -s.amount_minor end as amount_minor,
           e.spent_at::timestamptz as occurred_at,s.status,e.currency,e.category::text as category,payer.status as payer_status,
           e.created_at as recorded_at
    from public.expense e join public.expense_share s on s.expense_id=e.id
      left join public.expense_share payer on payer.expense_id=e.id and payer.user_id=e.paid_by
    where public.current_account_is_active()
      and ((e.paid_by=auth.uid() and s.user_id=p_person_id) or (e.paid_by=p_person_id and s.user_id=auth.uid()))
    union all
    select r.id,case when r.reversed_at is null then 'repayment' else 'reversal' end,
           coalesce(r.note,'Repayment'),case when r.to_user=auth.uid() then -r.amount_minor else r.amount_minor end,
           r.paid_at::timestamptz,null,r.currency,null,null,r.created_at
    from public.repayment r
    where public.current_account_is_active()
      and ((r.from_user=auth.uid() and r.to_user=p_person_id) or (r.to_user=auth.uid() and r.from_user=p_person_id))
  ) h
  order by h.occurred_at desc,h.recorded_at desc
$$;

notify pgrst,'reload schema';
