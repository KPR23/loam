-- A deleted account can't answer anything, but its unanswered shares and suggested edits stayed
-- pending, so friends saw them as waiting to be accepted forever. Deleting an account now does
-- what removing a friend does: declines what is still waiting. That covers shares the account (or
-- a person it added) owes, and shares on expenses they paid, which nobody could settle any more.
-- Edit suggestions that they made, or that only they could answer, are withdrawn.

create or replace function private.close_pending_of_deleted_accounts(p_ids uuid[]) returns void
language sql set search_path='' as $$
  update public.expense_share s set status='rejected',responded_at=now(),accepted_via_trust=false
  from public.expense e
  where e.id=s.expense_id and s.status='pending' and (s.user_id=any(p_ids) or e.paid_by=any(p_ids));
  update public.expense_edit_proposal p set status='withdrawn',responded_at=now()
  from public.expense e
  where e.id=p.expense_id and p.status='pending' and (p.proposed_by=any(p_ids) or e.created_by=any(p_ids));
$$;
revoke all on function private.close_pending_of_deleted_accounts(uuid[]) from public,anon,authenticated;

create or replace function private.close_pending_on_account_deletion() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  perform private.close_pending_of_deleted_accounts(
    array(select id from public.profile where id=new.id or managed_by=new.id));
  return null;
end $$;
revoke all on function private.close_pending_on_account_deletion() from public,anon,authenticated;

-- Removing a person without an account (managed_by set) has its own rules in remove_connection.
drop trigger if exists profile_closed_pending on public.profile;
create trigger profile_closed_pending after update of deleted_at on public.profile
  for each row when (old.deleted_at is null and new.deleted_at is not null and new.managed_by is null)
  execute function private.close_pending_on_account_deletion();

-- Accounts deleted before this.
select private.close_pending_of_deleted_accounts(array(
  select p.id from public.profile p left join public.profile m on m.id=p.managed_by
  where coalesce(m.deleted_at, case when p.managed_by is null then p.deleted_at end) is not null));
