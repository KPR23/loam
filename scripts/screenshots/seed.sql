-- Sample data for PR screenshots. Runs against a throwaway local Supabase stack after the PR's own
-- migrations, as the two users that scripts/screenshots/start-backend.sh creates. Everything is fake.
\set ON_ERROR_STOP on

begin;
select set_config('seed.julia', '00000000-0000-4000-8000-0000000000a1', true),
       set_config('seed.philip', '00000000-0000-4000-8000-0000000000b2', true);

insert into public.profile (id, display_name) values
  (current_setting('seed.julia')::uuid, 'Julia'),
  (current_setting('seed.philip')::uuid, 'Philip')
on conflict (id) do update set display_name = excluded.display_name;

insert into public.user_connection (user_a, user_b, created_by, accepted_at)
values (least(current_setting('seed.julia')::uuid, current_setting('seed.philip')::uuid),
        greatest(current_setting('seed.julia')::uuid, current_setting('seed.philip')::uuid),
        current_setting('seed.julia')::uuid, now());

-- Each row: days ago, amount in grosze, category, title, share paid by Julia and split with Philip (0 = private),
-- and an optional merchant.
create function pg_temp.add_expense(p_days int, p_amount int, p_category text, p_title text, p_partner_share int,
  p_merchant text default null)
returns void language plpgsql as $$
declare v_julia text := current_setting('seed.julia'); v_philip text := current_setting('seed.philip');
begin
  perform public.save_expense(jsonb_build_object(
    'id', gen_random_uuid(), 'amount_minor', p_amount, 'currency', 'PLN', 'category', p_category, 'title', p_title,
    'merchant', p_merchant, 'spent_at', current_date - p_days, 'paid_by', v_julia,
    'shares', case when p_partner_share = 0
      then jsonb_build_array(jsonb_build_object('user_id', v_julia, 'amount_minor', p_amount))
      else jsonb_build_array(jsonb_build_object('user_id', v_julia, 'amount_minor', p_amount - p_partner_share),
                             jsonb_build_object('user_id', v_philip, 'amount_minor', p_partner_share)) end));
end $$;

-- One of Julia's own expenses on a day of last month.
create function pg_temp.add_last_month(p_day int, p_amount int, p_category text, p_title text)
returns void language plpgsql as $$
declare v_julia text := current_setting('seed.julia');
begin
  perform public.save_expense(jsonb_build_object(
    'id', gen_random_uuid(), 'amount_minor', p_amount, 'currency', 'PLN', 'category', p_category, 'title', p_title,
    'spent_at', (date_trunc('month', current_date) - interval '1 month')::date + (p_day - 1), 'paid_by', v_julia,
    'shares', jsonb_build_array(jsonb_build_object('user_id', v_julia, 'amount_minor', p_amount))));
end $$;
set local role authenticated;
select set_config('request.jwt.claim.sub', current_setting('seed.julia'), true);

select pg_temp.add_expense(0, 4850,  'groceries',     'Weekly shop',        2425, 'Biedronka'),
       pg_temp.add_expense(0, 1890,  'dining',        'Lunch with Philip',  945),
       pg_temp.add_expense(1, 3200,  'transport',     'Train tickets',      0),
       pg_temp.add_expense(1, 2400,  'entertainment', 'Cinema',             1200),
       pg_temp.add_expense(2, 12900, 'shopping',      'Running shoes',      0),
       pg_temp.add_expense(3, 8700,  'utilities',     'Internet',           4350),
       pg_temp.add_expense(3, 1550,  'dining',        'Coffee and cake',    0),
       pg_temp.add_expense(4, 5600,  'health',        'Pharmacy',           0),
       pg_temp.add_expense(5, 21000, 'travel',        'Weekend trip',       10500),
       pg_temp.add_expense(6, 6400,  'groceries',     'Farmers market',     3200),
       pg_temp.add_expense(2, 7000,  'entertainment', 'Cinema night with the whole team and a very large popcorn', 3500,
                           'Multikino Złote Tarasy, Warszawa, Sala numer 7');

-- A split with items: Philip had the beer, Julia the salad, and the rest (the unlisted part) is shared.
-- Shares follow the items: sausages 2400 split two ways, beer 1800 Philip's, salad 1000 Julia's, 1800 shared.
select public.save_expense(jsonb_build_object(
  'id', gen_random_uuid(), 'amount_minor', 7000, 'currency', 'PLN', 'category', 'groceries', 'title', 'Sunday barbecue',
  -- Stay in the currently shown month: on the 1st, yesterday is last month.
  'spent_at', case when extract(day from current_date) > 1 then current_date - 1 else current_date end, 'paid_by', current_setting('seed.julia'),
  'shares', jsonb_build_array(jsonb_build_object('user_id', current_setting('seed.julia'), 'amount_minor', 3100),
                              jsonb_build_object('user_id', current_setting('seed.philip'), 'amount_minor', 3900)),
  'items', jsonb_build_array(
    jsonb_build_object('name', 'Sausages', 'amount_minor', 2400),
    jsonb_build_object('name', 'Beer', 'amount_minor', 1800, 'assignee_ids', jsonb_build_array(current_setting('seed.philip'))),
    jsonb_build_object('name', 'Salad', 'amount_minor', 1000, 'assignee_ids', jsonb_build_array(current_setting('seed.julia'))))));

-- An Apple Pay payment: no title, and a merchant whose Wallet descriptor Apple Intelligence cleaned
-- up, for its icon and history entry.
select pg_temp.add_expense(0, 1250, 'groceries', null, 0, 'ZABKA NKD0342');
select public.correct_wallet_merchant(e.id, current_setting('seed.julia')::uuid, 'ZABKA NKD0342', 'Żabka', true)
from public.expense e
where e.paid_by = current_setting('seed.julia')::uuid and e.merchant = 'ZABKA NKD0342';

-- Julia's own spending last month, on fixed days of it, so Home has something to compare this month with.
select pg_temp.add_last_month(1,  8000,  'groceries', 'Big shop'),
       pg_temp.add_last_month(2,  6400,  'transport', 'Monthly ticket'),
       pg_temp.add_last_month(3,  9300,  'dining',    'Dinner out'),
       pg_temp.add_last_month(18, 54000, 'housing',   'Rent');

-- Philip accepts the shared ones, so they show up in the balance rather than as waiting.
select set_config('request.jwt.claim.sub', current_setting('seed.philip'), true);
select public.respond_to_expense_share(e.id, 'accept')
from public.expense e
where e.paid_by = current_setting('seed.julia')::uuid
  and exists (select 1 from public.expense_share s where s.expense_id = e.id and s.user_id = current_setting('seed.philip')::uuid);

-- Someone Julia tracks without an account, for Friends. Adding one needs Pro, so Julia
-- holds it just for this and stays on the free plan for every other screen.
reset role;
select public.record_pro_entitlement(current_setting('seed.julia')::uuid, true, null);
set local role authenticated;
select set_config('request.jwt.claim.sub', current_setting('seed.julia'), true);
select public.create_placeholder_friend('Ola');
reset role;
select public.record_pro_entitlement(current_setting('seed.julia')::uuid, false, null);
commit;
