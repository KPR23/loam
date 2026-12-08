-- A category is personal: each person on a shared expense files their own share under
-- their own category, so a "Coffee" from one member can be "Cafes" for another and nobody
-- changes anyone else's statistics.
--
-- The expense's own category stays the creator's. A share without a category of its own
-- (everything before this, and a share the person hasn't filed yet) falls back to it.
-- A custom category is filed under 'other', like on the expense, and belongs to the person
-- whose share it is.
--
-- Additive only: older app versions never read the new columns and keep showing the expense's category.

alter table public.expense_share
  add column category public.expense_category,
  add column custom_category_id uuid references public.custom_category(id) on delete set null,
  add constraint expense_share_custom_category_other check(custom_category_id is null or category='other');
create index expense_share_custom_category_idx on public.expense_share(custom_category_id) where custom_category_id is not null;

-- Files the caller's own accepted share under one of their categories. Not an edit of the expense:
-- the version stays, nobody else's answer is touched and nothing is logged. The creator's category
-- is the expense's, so they change it by editing the expense.
-- With p_only_if_unfiled (the app filing a share on its own) a category the member or another device
-- already chose is left alone; the result says whether this call filed the share.
create function public.set_share_category(p_expense_id uuid,p_category public.expense_category,p_custom_category_id uuid default null,p_only_if_unfiled boolean default false)
returns boolean language plpgsql security definer set search_path='' as $$
declare v_uid uuid:=auth.uid(); e public.expense;
begin
  if not public.current_account_is_active() then raise exception 'Not authenticated'; end if;
  if p_category is null then raise exception 'Category is required'; end if;
  select * into e from public.expense where id=p_expense_id;
  if not found or e.created_by=v_uid then raise exception 'Expense not found'; end if;
  if p_custom_category_id is not null then
    if p_category<>'other' then raise exception 'Custom categories are filed under Other'; end if;
    if not private.has_pro(v_uid) then raise exception 'Custom categories need Loam Pro'; end if;
    if not exists(select 1 from public.custom_category where id=p_custom_category_id and owner_id=v_uid) then raise exception 'Category not found'; end if;
  end if;
  if not exists(select 1 from public.expense_share where expense_id=p_expense_id and user_id=v_uid and status='accepted')
    then raise exception 'Share not found'; end if;
  update public.expense_share set category=p_category,custom_category_id=p_custom_category_id
    where expense_id=p_expense_id and user_id=v_uid and status='accepted' and (not coalesce(p_only_if_unfiled,false) or category is null);
  return found;
end $$;
revoke all on function public.set_share_category(uuid,public.expense_category,uuid,boolean) from public,anon,authenticated;
grant execute on function public.set_share_category(uuid,public.expense_category,uuid,boolean) to authenticated;

notify pgrst,'reload schema';
