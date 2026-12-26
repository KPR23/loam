-- Names of everyone on the caller's expenses. The app knew only the caller's own friends, so
-- someone another participant added (a person without an account, or their friend) was named in
-- Balances and Activity, which resolve names here, but showed as "Partner" in the expense itself.
-- Removed friends are included: their old expenses keep their name.
-- This exposes nothing new: activity_page already names the same people to the same callers.
create function public.list_shared_people() returns table(user_id uuid,display_name text)
language sql stable security definer set search_path='' as $$
  select p.id,p.display_name from public.profile p
  where public.current_account_is_active() and p.id<>auth.uid() and p.display_name is not null
    and p.id in (select s.user_id from public.expense_share mine
      join public.expense_share s on s.expense_id=mine.expense_id where mine.user_id=auth.uid())
$$;
revoke all on function public.list_shared_people() from public,anon,authenticated;
grant execute on function public.list_shared_people() to authenticated;

notify pgrst,'reload schema';
