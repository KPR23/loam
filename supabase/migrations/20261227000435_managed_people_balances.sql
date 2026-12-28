-- People without an account can owe, or be owed by, someone other than the account that added
-- them: a friend pays for an expense all three are on. Only that friend saw the balance, and
-- could mark it as paid without the owner hearing of it.
-- * managed_balances() returns those balances to the owner.
-- * The owner gets an activity event, and so a push, when the friend records a repayment.
-- Balances nobody could ever settle are left out: between two people of the same owner, or with
-- someone whose account is gone.
-- Older app versions skip the new event kinds.

create function public.managed_balances()
returns table(from_user uuid,from_name text,to_user uuid,to_name text,currency text,amount_minor bigint)
language sql stable security definer set search_path='' as $$
  with managed as (
    select p.id from public.profile p where public.current_account_is_active() and p.managed_by=auth.uid() and p.deleted_at is null
  ), debts as (
    select s.user_id as debtor,e.paid_by as creditor,e.currency,s.amount_minor::bigint as amount
    from public.expense e join public.expense_share s on s.expense_id=e.id
      join public.expense_share payer on payer.expense_id=e.id and payer.user_id=e.paid_by
    where e.refunded_at is null and s.user_id<>e.paid_by and s.status='accepted' and payer.status='accepted'
      and (s.user_id in (select id from managed) or e.paid_by in (select id from managed))
    union all
    -- A repayment moves the balance the other way.
    select r.to_user,r.from_user,r.currency,r.amount_minor::bigint from public.repayment r
    where r.reversed_at is null and (r.from_user in (select id from managed) or r.to_user in (select id from managed))
  ), sides as (
    select debtor as person,creditor as other,currency,amount from debts where debtor in (select id from managed)
    union all
    select creditor,debtor,currency,-amount from debts where creditor in (select id from managed)
  ), net as (
    select person,other,currency,sum(amount)::bigint as owes from sides
    where other<>auth.uid()
      and exists(select 1 from public.profile o where o.id=other and o.deleted_at is null and o.managed_by is distinct from auth.uid())
    group by person,other,currency having sum(amount)<>0
  )
  select f.id,coalesce(f.display_name,'Someone'),t.id,coalesce(t.display_name,'Someone'),n.currency,abs(n.owes)
  from net n
  join public.profile f on f.id=case when n.owes>0 then n.person else n.other end
  join public.profile t on t.id=case when n.owes>0 then n.other else n.person end
$$;
revoke all on function public.managed_balances() from public,anon,authenticated;
grant execute on function public.managed_balances() to authenticated;

alter table public.activity_event drop constraint if exists activity_event_kind_check;
alter table public.activity_event add constraint activity_event_kind_check check (kind in (
  'shared','accepted','rejected','edited','participant_removed','deleted','proposal_created','proposal_accepted',
  'proposal_rejected','auto_accepted','proposal_superseded','repayment_recorded','repayment_reversed','repayment_received',
  'wallet_title_corrected','wallet_merchant_corrected','wallet_category_corrected','refunded','refund_undone',
  'share_category_changed','wallet_merchant_reverted','wallet_category_reverted',
  'managed_repayment_recorded','managed_repayment_received'
));

create or replace function private.notification_category(p_kind text) returns text
language sql immutable set search_path='' as $$
  select case p_kind
    when 'shared' then 'requests' when 'proposal_created' then 'requests'
    when 'accepted' then 'replies' when 'rejected' then 'replies' when 'proposal_accepted' then 'replies'
      when 'proposal_rejected' then 'replies' when 'auto_accepted' then 'replies'
    when 'repayment_recorded' then 'repayments' when 'repayment_reversed' then 'repayments'
      when 'repayment_received' then 'repayments'
    when 'managed_repayment_recorded' then 'repayments' when 'managed_repayment_received' then 'repayments'
    else 'changes' end
$$;

-- A trigger of its own, so the events of the two people involved stay as they are. The note is
-- left out: it was written for the other person.
create function private.log_managed_repayment_activity() returns trigger
language plpgsql security definer set search_path='' as $$
declare v_actor uuid:=coalesce(auth.uid(),new.from_user); v_other uuid;
begin
  v_other:=case when v_actor=new.from_user then new.to_user else new.from_user end;
  insert into public.activity_event(audience_user_id,kind,actor_id,recipient_id,recipient_ids,repayment_id,
    expense_title,category,affected_share_minor,expense_total_minor,currency)
  select p.managed_by,case when v_actor=new.to_user then 'managed_repayment_received' else 'managed_repayment_recorded' end,
    v_actor,v_other,array[v_other],new.id,'Repayment','other',new.amount_minor,new.amount_minor,new.currency
  from public.profile p
  where p.id=v_other and p.deleted_at is null and p.managed_by is not null and p.managed_by<>v_actor;
  return new;
end $$;
revoke all on function private.log_managed_repayment_activity() from public,anon,authenticated;
create trigger activity_managed_repayment_recorded after insert on public.repayment
  for each row execute function private.log_managed_repayment_activity();

notify pgrst,'reload schema';
