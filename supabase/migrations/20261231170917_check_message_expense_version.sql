-- A message can stay open while its author edits the expense. Lock the same row
-- as save_expense and check the version the recipient actually saw. Keep the
-- existing two-argument API for released clients and reuse its consent checks.
create function public.respond_to_expense_share_at_version(
  p_expense_id uuid, p_action text, p_expected_version bigint
) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.current_account_is_active() then raise exception 'Not authenticated'; end if;
  perform 1 from public.expense e
    where e.id = p_expense_id and e.version = p_expected_version
      and exists (select 1 from public.expense_share s
                  where s.expense_id = e.id and s.user_id = auth.uid() and s.status = 'pending')
    for update of e;
  if not found then raise exception 'Pending expense changed or unavailable'; end if;
  perform public.respond_to_expense_share(p_expense_id, p_action);
end $$;

revoke all on function public.respond_to_expense_share_at_version(uuid,text,bigint) from public, anon, authenticated;
grant execute on function public.respond_to_expense_share_at_version(uuid,text,bigint) to authenticated;
notify pgrst, 'reload schema';
