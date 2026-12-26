-- Reading expenses evaluates share_read on every share row, and the SECURITY DEFINER
-- helper can't be inlined, so large accounts paid one function call per row.
-- The first arm admits the caller's own rows without it. It adds no access: a caller
-- who owns a share of an expense already passes can_read_expense_shares for it.
-- Keep the active-account check in that arm, or deleted accounts would read their rows.
alter policy share_read on public.expense_share using (
  (user_id = (select auth.uid()) and (select public.current_account_is_active()))
  or private.can_read_expense_shares(expense_id)
);
