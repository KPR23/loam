-- A friend can only be removed once the two are settled up. That zero is the shared expenses minus
-- the repayments, so deleting one of the expenses later left its repayment behind and brought back
-- a balance, for both of them, that neither had in fact run up. Deleting an expense now records a
-- settlement with each participant its creator is no longer connected to, for whatever part of the
-- balance the deletion would otherwise have created. A debt that was still open goes away with its
-- expense as before. People still connected keep the difference, because one of them is owed it.

-- Settlements the database makes, not something either person paid, so nobody is notified.
alter table public.repayment add column is_automatic boolean not null default false;

drop trigger activity_repayment_recorded on public.repayment;
create trigger activity_repayment_recorded after insert on public.repayment
  for each row when (not new.is_automatic) execute function private.log_repayment_activity();
drop trigger activity_managed_repayment_recorded on public.repayment;
create trigger activity_managed_repayment_recorded after insert on public.repayment
  for each row when (not new.is_automatic) execute function private.log_managed_repayment_activity();

create function private.keep_removed_friends_settled() returns trigger
language plpgsql security definer set search_path='' as $$
declare v_friend uuid; v_change bigint; v_before bigint; v_after bigint; v_excess bigint;
begin
  if old.refunded_at is not null then return old; end if;
  for v_friend,v_change in
    -- Positive when they owe the creator for this expense.
    select x.friend,x.owed from (
      select case when old.paid_by=old.created_by then s.user_id else old.paid_by end as friend,
        case when old.paid_by=old.created_by then s.amount_minor else -s.amount_minor end as owed
      from public.expense_share s
        join public.expense_share payer on payer.expense_id=old.id and payer.user_id=old.paid_by
      where s.expense_id=old.id and s.user_id<>old.paid_by and old.created_by in (old.paid_by,s.user_id)
        and s.status='accepted' and payer.status='accepted'
    ) x join public.profile p on p.id=x.friend
    -- A removed person without an account has no balance with their owner at all.
    where p.managed_by is distinct from old.created_by
      and not exists(select 1 from public.user_connection c where c.accepted_at is not null
        and c.user_a=least(old.created_by,x.friend) and c.user_b=greatest(old.created_by,x.friend))
    -- Everyone locks their pairs in the same order, so two deletions can't wait on each other.
    order by x.friend
  loop
    -- The keys repayments take, in both directions, so that deletions and repayments between the
    -- two that overlap each see what the other left.
    perform pg_advisory_xact_lock(hashtextextended(least(old.created_by,v_friend)::text||greatest(old.created_by,v_friend)::text||old.currency,0));
    perform pg_advisory_xact_lock(hashtextextended(greatest(old.created_by,v_friend)::text||least(old.created_by,v_friend)::text||old.currency,0));
    select coalesce(sum(b.owed),0) into v_before from (
      select case when e.paid_by=old.created_by then s.amount_minor else -s.amount_minor end as owed
      from public.expense e join public.expense_share s on s.expense_id=e.id
        join public.expense_share payer on payer.expense_id=e.id and payer.user_id=e.paid_by
      where e.currency=old.currency and e.refunded_at is null and s.status='accepted' and payer.status='accepted'
        and ((e.paid_by=old.created_by and s.user_id=v_friend) or (e.paid_by=v_friend and s.user_id=old.created_by))
      union all
      select case when r.to_user=old.created_by then -r.amount_minor else r.amount_minor end
      from public.repayment r
      where r.currency=old.currency and r.reversed_at is null
        and ((r.from_user=old.created_by and r.to_user=v_friend) or (r.from_user=v_friend and r.to_user=old.created_by))
    ) b;
    v_after:=v_before-v_change;
    -- The deletion may shrink a balance down to zero, but not grow it or turn it around.
    v_excess:=v_after-least(greatest(v_after,least(v_before,0)),greatest(v_before,0));
    if v_excess<>0 then
      insert into public.repayment(from_user,to_user,amount_minor,currency,paid_at,operation_id,is_automatic)
      values(case when v_excess>0 then v_friend else old.created_by end,
        case when v_excess>0 then old.created_by else v_friend end,
        abs(v_excess),old.currency,current_date,gen_random_uuid(),true);
    end if;
  end loop;
  return old;
end $$;
revoke all on function private.keep_removed_friends_settled() from public,anon,authenticated;

create trigger expense_deletion_keeps_removed_friends_settled before delete on public.expense
  for each row execute function private.keep_removed_friends_settled();
