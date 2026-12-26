-- An Apple Intelligence correction, or its undo, bumps the expense version without touching what
-- a friend's pending edit suggestion was about, but accepting requires the versions to match, so
-- the suggestion could never be accepted. Move it onto the new version, and carry the corrected
-- merchant or category into it where the friend had not changed that field, so that accepting
-- doesn't bring the old value back. Ordinary edits still withdraw suggestions.
-- Remembers that a value was the friend's own change. Comparing values alone can't tell once a
-- correction happens to match what they suggested, and an undo would then overwrite it.
alter table public.expense_edit_proposal
  add column if not exists merchant_suggested boolean not null default false,
  add column if not exists category_suggested boolean not null default false;

create or replace function private.rebase_proposals_on_correction() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  update public.expense_edit_proposal p set base_version=new.version,
    merchant_suggested=p.merchant_suggested or p.merchant is distinct from old.merchant,
    category_suggested=p.category_suggested or p.category<>old.category or p.clears_custom_category,
    merchant=case when p.merchant_suggested or p.merchant is distinct from old.merchant
      then p.merchant else new.merchant end,
    category=case when p.category_suggested or p.category<>old.category or p.clears_custom_category
      then p.category else new.category end
  where p.expense_id=new.id and p.status='pending' and p.base_version=old.version;
  return null;
end $$;
revoke all on function private.rebase_proposals_on_correction() from public,anon,authenticated;

drop trigger if exists expense_correction_keeps_proposals on public.expense;
create trigger expense_correction_keeps_proposals after update on public.expense
  for each row when (old.version<>new.version and (old.ai_corrections<>new.ai_corrections
    or (old.merchant_corrected_by_ai and not new.merchant_corrected_by_ai)
    or (old.category_corrected_by_ai and not new.category_corrected_by_ai)))
  execute function private.rebase_proposals_on_correction();

-- Suggestions already left behind can only be declined, and which change left them behind isn't
-- recorded, so withdraw them.
update public.expense_edit_proposal p set status='withdrawn',responded_at=now()
from public.expense e
where e.id=p.expense_id and p.status='pending' and p.base_version<>e.version;
