-- Two people can owe each other in several currencies, while the money that settles it moves once,
-- in one currency. settle_balance records that payment against every open balance between the two.
-- * Paying it all closes them. Paying more leaves the rest owed the other way, in the currency paid.
-- * Paying part of it lowers each balance by the same share, in its own currency. Converting what is
--   left instead would let a caller raise a debt with a skewed rate, again and again.
-- * The caller converts, since rates live in the app, and sends the converted balance it showed. It
--   must be near what a rough rate gives, so a made-up total can't wipe out a debt.
-- * It also sends the balances behind it. If they changed since, nothing is recorded, so the same
--   debt can't be settled twice, by either side or by a retry from an old screen.
-- * Unlike create_repayment, it may pay more than is owed; the rest is then owed the other way.
-- A settlement is one repayment row per currency, so everything that adds up balances, and older
-- app versions, need no changes. One of its rows carries what was in fact paid; history and
-- activity show that one alone.
alter table public.repayment
  add column settlement_id uuid,
  add column settlement_amount_minor integer check (settlement_amount_minor>0),
  add column settlement_currency text check (settlement_currency in ('PLN','EUR','USD')),
  add constraint repayment_settlement_check check ((settlement_amount_minor is null)=(settlement_currency is null)
    and (settlement_amount_minor is null or settlement_id is not null));

-- p_net_minor and p_balances are signed like balance_snapshot: positive when the other person owes
-- the caller. p_balances is [{"currency":"EUR","amount_minor":-10000}, …], every open balance between the two.
create function public.settle_balance(p_person_id uuid,p_is_received boolean,p_amount_minor integer,p_currency text,
  p_net_minor integer,p_balances jsonb,p_note text,p_paid_at date,p_operation_id uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  v_uid uuid:=auth.uid(); v_id uuid; v_currency text; v_left bigint; v_share numeric; v_balances jsonb;
  v_owed bigint:=abs(p_net_minor::bigint); v_direction integer:=case when p_is_received then -1 else 1 end;
begin
  if not public.current_account_is_active() or p_person_id is null or p_person_id=v_uid or p_is_received is null
     or p_paid_at is null or p_operation_id is null
     or coalesce(p_amount_minor,0)<=0 or coalesce(p_currency,'') not in ('PLN','EUR','USD')
     or coalesce(sign(p_net_minor),0)<>-v_direction or coalesce(jsonb_typeof(p_balances),'')<>'array' then
    raise exception 'Invalid repayment';
  end if;
  select id into v_id from public.repayment where operation_id=p_operation_id and v_uid in (from_user,to_user);
  if v_id is not null then return v_id; end if;
  -- The keys every other write to a balance takes, in both directions and in one order.
  foreach v_currency in array array['EUR','PLN','USD'] loop
    perform pg_advisory_xact_lock(hashtextextended(least(v_uid,p_person_id)::text||greatest(v_uid,p_person_id)::text||v_currency,0));
    perform pg_advisory_xact_lock(hashtextextended(greatest(v_uid,p_person_id)::text||least(v_uid,p_person_id)::text||v_currency,0));
  end loop;
  if not public.current_account_is_active() then raise exception 'Account is closed'; end if;
  -- The same operation may have finished while this one waited.
  select id into v_id from public.repayment where operation_id=p_operation_id and v_uid in (from_user,to_user);
  if v_id is not null then return v_id; end if;

  -- Read once: accepting an expense takes none of these locks, and a debt that appears from here on
  -- must stay open rather than be settled along.
  select jsonb_object_agg(currency,amount_minor) into v_balances from public.balance_snapshot() where person_id=p_person_id;
  if v_balances is null or v_balances is distinct from (
       select jsonb_object_agg(x.currency,x.amount_minor)
       from jsonb_to_recordset(p_balances) as x(currency text,amount_minor bigint) where x.currency is not null) then
    raise exception 'Balance changed. Check it again';
  end if;
  -- Rough rates in PLN. A real one may be up to 30% off, and each conversion rounds by up to one minor unit.
  if (with rate(currency,pln) as (values ('PLN',1.0),('EUR',4.3),('USD',3.8)),
      converted as (
        select b.value::numeric*own.pln/paid.pln as amount,b.key<>p_currency as is_foreign
        from jsonb_each_text(v_balances) b join rate own on own.currency=b.key join rate paid on paid.currency=p_currency)
      select abs(p_net_minor-sum(amount))>coalesce(sum(0.3*abs(amount)+1) filter(where is_foreign),0) from converted) then
    raise exception 'Invalid repayment';
  end if;
  -- Rounding up is fine; anything far beyond the debt is a typing mistake.
  if p_amount_minor>v_owed+greatest(v_owed/10,10000) then raise exception 'Repayment far exceeds the debt'; end if;

  -- The share of the debt still open, and what was paid beyond it.
  v_share:=greatest(v_owed-p_amount_minor,0)::numeric/v_owed;
  v_left:=v_direction*greatest(p_amount_minor-v_owed,0);
  with change as (
    -- Positive rows are paid by the caller, negative ones to them.
    select c.currency,case when c.currency=p_currency then v_left else 0 end
      +round(b.amount*v_share)::bigint-b.amount as delta
    from unnest(array['PLN','EUR','USD']) c(currency)
      cross join lateral (select coalesce((v_balances->>c.currency)::bigint,0) as amount) b
  ), ranked as (
    -- The row that goes the way the money did leads the settlement.
    select currency,delta,sign(delta)=v_direction as is_forward,
      row_number() over(order by (sign(delta)=v_direction) desc,abs(delta) desc,currency)=1 as is_lead
    from change where delta<>0
  ), inserted as (
    insert into public.repayment(from_user,to_user,amount_minor,currency,note,paid_at,operation_id,
      settlement_id,settlement_amount_minor,settlement_currency)
    select case when delta>0 then v_uid else p_person_id end,case when delta>0 then p_person_id else v_uid end,
      abs(delta)::integer,currency,case when is_lead then p_note end,p_paid_at,
      case when is_lead then p_operation_id else gen_random_uuid() end,
      p_operation_id,
      case when is_lead then p_amount_minor end,case when is_lead then p_currency end
    from ranked
    -- Without a row going the way the money did, the total made no sense or the payment rounds to nothing.
    where exists(select 1 from ranked where is_forward)
    returning id,operation_id
  )
  select id into v_id from inserted where operation_id=p_operation_id;
  if v_id is null then raise exception 'Invalid repayment'; end if;
  return v_id;
end $$;
revoke all on function public.settle_balance(uuid,boolean,integer,text,integer,jsonb,text,date,uuid) from public,anon,authenticated;
grant execute on function public.settle_balance(uuid,boolean,integer,text,integer,jsonb,text,date,uuid) to authenticated;

-- One entry per settlement, with the amount that was paid.
create or replace function public.balance_history(p_person_id uuid)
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
           coalesce(r.note,'Repayment'),
           case when r.to_user=auth.uid() then -1 else 1 end*coalesce(r.settlement_amount_minor,r.amount_minor),
           r.paid_at::timestamptz,null,coalesce(r.settlement_currency,r.currency),null,null,false,r.created_at
    from public.repayment r
    where public.current_account_is_active()
      and (r.settlement_id is null or r.settlement_amount_minor is not null)
      and ((r.from_user=auth.uid() and r.to_user=p_person_id) or (r.to_user=auth.uid() and r.from_user=p_person_id))
  ) h
  order by h.occurred_at desc,h.recorded_at desc
$$;

create or replace function private.log_repayment_activity() returns trigger
language plpgsql security definer set search_path='' as $$
declare v_kind text; v_actor uuid; v_amount integer:=coalesce(new.settlement_amount_minor,new.amount_minor);
begin
  v_actor:=coalesce(auth.uid(),new.from_user);
  if tg_op='INSERT' then v_kind:=case when v_actor=new.to_user then 'repayment_received' else 'repayment_recorded' end;
  elsif old.reversed_at is null and new.reversed_at is not null then v_kind:='repayment_reversed';
  else return new; end if;
  insert into public.activity_event(audience_user_id,kind,actor_id,recipient_id,recipient_ids,repayment_id,
    expense_title,category,affected_share_minor,expense_total_minor,currency)
  select u,v_kind,v_actor,case when v_actor=new.from_user then new.to_user else new.from_user end,
    array[case when v_actor=new.from_user then new.to_user else new.from_user end],new.id,
    coalesce(nullif(btrim(new.note),''),'Repayment'),'other',v_amount,v_amount,coalesce(new.settlement_currency,new.currency)
  from unnest(array[new.from_user,new.to_user]) u;
  return new;
end $$;

create or replace function private.log_managed_repayment_activity() returns trigger
language plpgsql security definer set search_path='' as $$
declare v_actor uuid:=coalesce(auth.uid(),new.from_user); v_other uuid; v_amount integer:=coalesce(new.settlement_amount_minor,new.amount_minor);
begin
  v_other:=case when v_actor=new.from_user then new.to_user else new.from_user end;
  insert into public.activity_event(audience_user_id,kind,actor_id,recipient_id,recipient_ids,repayment_id,
    expense_title,category,affected_share_minor,expense_total_minor,currency)
  select p.managed_by,case when v_actor=new.to_user then 'managed_repayment_received' else 'managed_repayment_recorded' end,
    v_actor,v_other,array[v_other],new.id,'Repayment','other',v_amount,v_amount,coalesce(new.settlement_currency,new.currency)
  from public.profile p
  where p.id=v_other and p.deleted_at is null and p.managed_by is not null and p.managed_by<>v_actor;
  return new;
end $$;

drop trigger activity_repayment_recorded on public.repayment;
create trigger activity_repayment_recorded after insert on public.repayment
  for each row when (not new.is_automatic and (new.settlement_id is null or new.settlement_amount_minor is not null))
  execute function private.log_repayment_activity();
drop trigger activity_managed_repayment_recorded on public.repayment;
create trigger activity_managed_repayment_recorded after insert on public.repayment
  for each row when (not new.is_automatic and (new.settlement_id is null or new.settlement_amount_minor is not null))
  execute function private.log_managed_repayment_activity();

notify pgrst,'reload schema';
