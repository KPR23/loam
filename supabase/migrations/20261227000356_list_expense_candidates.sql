-- "Suggest changes" offered all of the viewer's friends, but the server only accepts people the
-- expense's owner is connected to, so suggesting anyone else always failed.
-- The caller's friends who are also friends with the owner of an expense the caller is on.
create function public.list_expense_candidates(p_expense_id uuid) returns table(user_id uuid)
language sql stable security definer set search_path='' as $$
  select f.friend from public.expense e
  join public.expense_share mine on mine.expense_id=e.id and mine.user_id=auth.uid()
  cross join lateral (select case when c.user_a=auth.uid() then c.user_b else c.user_a end as friend
    from public.user_connection c where c.accepted_at is not null and auth.uid() in (c.user_a,c.user_b)) f
  join public.user_connection o on o.accepted_at is not null
    and o.user_a=least(e.created_by,f.friend) and o.user_b=greatest(e.created_by,f.friend)
  where public.current_account_is_active() and e.id=p_expense_id
$$;
revoke all on function public.list_expense_candidates(uuid) from public,anon,authenticated;
grant execute on function public.list_expense_candidates(uuid) to authenticated;

notify pgrst,'reload schema';
