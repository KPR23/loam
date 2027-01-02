-- One named sample-data scenario (scenarios.tsv) for one account. Everything is fake.
-- Run with psql after the subject account exists and seed.sql has created Philip:
--   psql "$DB_URL" --single-transaction -v scenario=pending -v subject=<uuid> -v partner=<philip's uuid> -f scenarios.sql
-- It has no begin/commit of its own, so the caller decides what else commits with it (seed-staging.sh
-- commits its delete only together with the load).
-- Dates are relative to today, so "this month" and "last month" always mean the current ones. Every
-- expense goes through save_expense and respond_to_expense_share like the app does, so the data follows
-- the current migrations.
\set ON_ERROR_STOP on

select set_config('seed.scenario', :'scenario', true),
       set_config('seed.subject', :'subject', true),
       set_config('seed.partner', :'partner', true);

-- A day this month, n days ago but never before the 1st, so it stays in this month.
create function pg_temp.this_month(p_days_ago int) returns date language sql as $$
  select greatest(date_trunc('month', current_date)::date, current_date - p_days_ago)
$$;

-- Day n (1-based) of last month.
create function pg_temp.last_month(p_day int) returns date language sql as $$
  select (date_trunc('month', current_date) - interval '1 month')::date + (p_day - 1)
$$;

-- Saves an expense as p_creator, who pays it. p_other is the other participant (null = private) and
-- p_other_share their part in minor units; the payer's part is the rest (0 = paid in full for them).
create function pg_temp.add(p_creator uuid, p_spent date, p_amount int, p_category text, p_title text,
                            p_other uuid default null, p_other_share int default 0, p_currency text default 'PLN')
returns uuid language plpgsql as $$
declare v_id uuid := gen_random_uuid();
begin
  perform set_config('request.jwt.claim.sub', p_creator::text, true);
  perform public.save_expense(jsonb_build_object(
    'id', v_id, 'amount_minor', p_amount, 'currency', p_currency, 'category', p_category, 'title', p_title,
    'spent_at', p_spent, 'paid_by', p_creator,
    'shares', case when p_other is null
      then jsonb_build_array(jsonb_build_object('user_id', p_creator, 'amount_minor', p_amount))
      else jsonb_build_array(jsonb_build_object('user_id', p_creator, 'amount_minor', p_amount - p_other_share),
                             jsonb_build_object('user_id', p_other, 'amount_minor', p_other_share)) end));
  return v_id;
end $$;

-- p_responder accepts or rejects their pending share of an expense.
create function pg_temp.respond(p_responder uuid, p_expense uuid, p_action text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', p_responder::text, true);
  perform public.respond_to_expense_share(p_expense, p_action);
end $$;

-- A friend without an account, added by p_owner. Adding one needs Pro, so an owner without it holds it
-- only for this.
create function pg_temp.placeholder(p_owner uuid, p_name text) returns uuid language plpgsql as $$
declare v_id uuid; v_had_pro boolean;
begin
  reset role;
  -- Reloading a scenario (seed-staging.sh) reuses the friend it added last time instead of adding another.
  select p.id into v_id from public.profile p
  where p.managed_by = p_owner and p.display_name = p_name and p.deleted_at is null limit 1;
  if v_id is not null then
    set local role authenticated;
    return v_id;
  end if;
  v_had_pro := private.has_pro(p_owner);
  if not v_had_pro then perform public.record_pro_entitlement(p_owner, true, null); end if;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub', p_owner::text, true);
  select f.user_id into v_id from public.create_placeholder_friend(p_name) f;
  reset role;
  if not v_had_pro then perform public.record_pro_entitlement(p_owner, false, null); end if;
  set local role authenticated;
  return v_id;
end $$;

create function pg_temp.seed() returns void language plpgsql as $$
declare
  s uuid := current_setting('seed.subject')::uuid;
  p uuid := current_setting('seed.partner')::uuid;
  scenario text := current_setting('seed.scenario');
  e uuid;
  ola uuid;
begin
  case scenario
  when 'empty' then
    null;

  when 'month-up' then
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.last_month(3), 4200, 'groceries', 'Groceries', p, 2100), 'accept');
    perform pg_temp.add(s, pg_temp.last_month(9), 3500, 'transport', 'Bus pass');
    perform pg_temp.add(s, pg_temp.last_month(18), 2800, 'dining', 'Pizza');
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(0), 18900, 'groceries', 'Big weekly shop', p, 9450), 'accept');
    perform pg_temp.add(s, pg_temp.this_month(1), 34900, 'shopping', 'Winter jacket');
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(2), 12600, 'dining', 'Dinner out', p, 6300), 'accept');
    perform pg_temp.add(s, pg_temp.this_month(3), 21000, 'travel', 'Train to Gdańsk');
    perform pg_temp.add(s, pg_temp.this_month(4), 9900, 'entertainment', 'Concert tickets');
    perform pg_temp.add(s, pg_temp.this_month(5), 15500, 'utilities', 'Electricity');

  when 'month-down' then
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.last_month(2), 24800, 'groceries', 'Big weekly shop', p, 12400), 'accept');
    perform pg_temp.add(s, pg_temp.last_month(5), 59900, 'shopping', 'Headphones');
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.last_month(8), 18400, 'dining', 'Birthday dinner', p, 9200), 'accept');
    perform pg_temp.add(s, pg_temp.last_month(12), 32000, 'travel', 'Weekend in Kraków');
    perform pg_temp.add(s, pg_temp.last_month(15), 15500, 'utilities', 'Electricity');
    perform pg_temp.add(s, pg_temp.last_month(20), 12900, 'health', 'Dentist');
    perform pg_temp.add(s, pg_temp.last_month(26), 8900, 'entertainment', 'Theatre');
    perform pg_temp.add(s, pg_temp.this_month(0), 2400, 'dining', 'Coffee');
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(2), 6800, 'groceries', 'Groceries', p, 3400), 'accept');

  when 'previous-month-only' then
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.last_month(4), 8600, 'groceries', 'Groceries', p, 4300), 'accept');
    perform pg_temp.add(s, pg_temp.last_month(10), 4500, 'transport', 'Taxi');
    perform pg_temp.add(s, pg_temp.last_month(14), 15500, 'utilities', 'Electricity');
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.last_month(21), 7200, 'dining', 'Sushi', p, 3600), 'accept');
    perform pg_temp.add(s, pg_temp.last_month(27), 3900, 'entertainment', 'Cinema');

  when 'pending' then
    -- Waiting on Philip.
    perform pg_temp.add(s, pg_temp.this_month(0), 5600, 'groceries', 'Groceries', p, 2800);
    perform pg_temp.add(s, pg_temp.this_month(1), 14000, 'utilities', 'Internet and phone', p, 7000);
    -- Waiting on you.
    perform pg_temp.add(p, pg_temp.this_month(0), 9800, 'dining', 'Dinner at Philip''s', s, 4900);
    perform pg_temp.add(p, pg_temp.this_month(2), 42000, 'travel', 'Airbnb deposit', s, 21000);
    -- One you declined, and a settled one for contrast.
    perform pg_temp.respond(s, pg_temp.add(p, pg_temp.this_month(3), 3000, 'entertainment', 'Bowling', s, 1500), 'reject');
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(4), 6400, 'transport', 'Uber home', p, 3200), 'accept');
    perform pg_temp.add(s, pg_temp.this_month(1), 2300, 'dining', 'Coffee and cake');

  when 'paid-for-others' then
    ola := pg_temp.placeholder(s, 'Ola');
    -- Paid in full for Philip (your share 0), accepted.
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(0), 12000, 'entertainment', 'Philip''s concert ticket', p, 12000), 'accept');
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(2), 4500, 'dining', 'Philip''s lunch', p, 4500), 'accept');
    -- Paid in full for Ola, who has no account (accepted automatically).
    perform pg_temp.add(s, pg_temp.this_month(1), 8000, 'shopping', 'Gift for Ola''s sister', ola, 8000);
    -- Split ones and private ones, so the line under the total has something to compare with.
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(3), 9600, 'groceries', 'Groceries', p, 4800), 'accept');
    -- Edited an hour after it was split, so its history has changes to open. Ola's share stays
    -- the same, which keeps her automatic accept below the edit.
    e := pg_temp.add(s, pg_temp.this_month(4), 5200, 'dining', 'Brunch', ola, 2600);
    reset role;
    update public.activity_event set occurred_at = occurred_at - interval '1 hour' where expense_id = e;
    update public.expense_share set responded_at = responded_at - interval '1 hour' where expense_id = e;
    set local role authenticated;
    perform set_config('request.jwt.claim.sub', s::text, true);
    perform public.save_expense(jsonb_build_object(
      'id', e, 'amount_minor', 6900, 'currency', 'PLN', 'category', 'dining', 'title', 'Brunch with Ola',
      'spent_at', pg_temp.this_month(4), 'paid_by', s,
      'shares', jsonb_build_array(jsonb_build_object('user_id', s, 'amount_minor', 4300),
                                  jsonb_build_object('user_id', ola, 'amount_minor', 2600))), 1);
    perform pg_temp.add(s, pg_temp.this_month(1), 3500, 'transport', 'Bus pass');
    -- Philip paid in full for you once.
    perform pg_temp.respond(s, pg_temp.add(p, pg_temp.this_month(2), 5200, 'dining', 'Your pizza', s, 5200), 'accept');

  when 'shared-with-stranger' then
    -- Philip split with you and with Zosia, who has no account and whom only he added.
    ola := pg_temp.placeholder(p, 'Zosia');
    e := gen_random_uuid();
    perform set_config('request.jwt.claim.sub', p::text, true);
    perform public.save_expense(jsonb_build_object(
      'id', e, 'amount_minor', 9000, 'currency', 'PLN', 'category', 'travel', 'title', 'Cabin weekend',
      'spent_at', pg_temp.this_month(0), 'paid_by', ola,
      'shares', jsonb_build_array(jsonb_build_object('user_id', s, 'amount_minor', 3000),
                                  jsonb_build_object('user_id', p, 'amount_minor', 3000),
                                  jsonb_build_object('user_id', ola, 'amount_minor', 3000))));
    perform pg_temp.respond(s, e, 'accept');

  when 'friend-owes-friend' then
    -- You added Zosia, who has no account. Philip paid for the three of you, and she paid part of it back.
    ola := pg_temp.placeholder(s, 'Zosia');
    e := gen_random_uuid();
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(1), 8000, 'groceries', 'Groceries', p, 4000), 'accept');
    perform set_config('request.jwt.claim.sub', s::text, true);
    perform public.save_expense(jsonb_build_object(
      'id', e, 'amount_minor', 9000, 'currency', 'PLN', 'category', 'travel', 'title', 'Cabin weekend',
      'spent_at', pg_temp.this_month(0), 'paid_by', p,
      'shares', jsonb_build_array(jsonb_build_object('user_id', s, 'amount_minor', 3000),
                                  jsonb_build_object('user_id', p, 'amount_minor', 3000),
                                  jsonb_build_object('user_id', ola, 'amount_minor', 3000))));
    perform pg_temp.respond(p, e, 'accept');
    perform public.create_received_repayment(ola, 1000, 'PLN', null, current_date, gen_random_uuid());

  when 'long-names' then
    ola := pg_temp.placeholder(s, 'Aleksandra Grzegorzewska-Szczebrzeszyńska from the climbing club');
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(0), 18450, 'groceries',
      'Weekly groceries from the big supermarket on the other side of town, including cleaning supplies', p, 9225), 'accept');
    perform pg_temp.add(s, pg_temp.this_month(1), 32900, 'travel',
      'Bilety kolejowe Warszawa Centralna – Szklarska Poręba Górna z przesiadką we Wrocławiu', ola, 16450);
    perform pg_temp.add(s, pg_temp.this_month(2), 7700, 'dining', 'Śniadanie w kawiarni przy Krakowskim Przedmieściu');
    perform pg_temp.add(p, pg_temp.this_month(3), 26000, 'entertainment',
      'Two tickets for the extended director''s cut screening with the orchestra', s, 13000);

  when 'large-amounts' then
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(0), 123456789, 'shopping', 'Flat deposit', p, 61728394), 'accept');
    perform pg_temp.add(s, pg_temp.this_month(1), 9876543, 'travel', 'Round-the-world trip', null, 0, 'EUR');
    perform pg_temp.add(s, pg_temp.this_month(2), 4500000, 'shopping', 'Car', null, 0, 'USD');
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(3), 1999999999, 'utilities', 'Renovation, all of it', p, 999999999), 'accept');
    perform pg_temp.add(s, pg_temp.this_month(4), 1, 'dining', 'Gum');
    perform pg_temp.add(s, pg_temp.last_month(10), 25000000, 'shopping', 'Furniture');

  when 'mutual-debts' then
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(1), 20000, 'travel', 'Hotel in Berlin', p, 10000, 'EUR'), 'accept');
    perform pg_temp.respond(s, pg_temp.add(p, pg_temp.this_month(0), 10000, 'dining', 'Dinner out', s, 5000), 'accept');

  when 'multi-currency' then
    perform pg_temp.add(s, pg_temp.this_month(0), 2450, 'dining', 'Lunch in New York', null, 0, 'USD');
    perform pg_temp.respond(p, pg_temp.add(s, pg_temp.this_month(0), 8600, 'transport', 'Airport taxi', p, 4300, 'USD'), 'accept');
    perform pg_temp.add(s, pg_temp.this_month(0), 3200, 'groceries', 'Groceries');
    perform pg_temp.add(s, pg_temp.this_month(1), 1290, 'entertainment', 'Museum in Berlin', null, 0, 'EUR');
    perform pg_temp.add(s, pg_temp.this_month(1), 4500, 'transport', 'Train to the airport');
    perform pg_temp.respond(s, pg_temp.add(p, pg_temp.this_month(1), 12000, 'transport', 'Car rental', s, 6000, 'EUR'), 'accept');

  else
    raise exception 'Unknown scenario %', scenario;
  end case;
end $$;

-- The subject is "Julia" on screen (the test account button's name), except where the scenario renames it.
update public.profile set display_name = 'Julia' where id = current_setting('seed.subject')::uuid;
-- Connected to Philip, except the empty account.
insert into public.user_connection (user_a, user_b, created_by, accepted_at)
select least(current_setting('seed.subject')::uuid, current_setting('seed.partner')::uuid),
       greatest(current_setting('seed.subject')::uuid, current_setting('seed.partner')::uuid),
       current_setting('seed.subject')::uuid, now()
where current_setting('seed.scenario') <> 'empty'
on conflict do nothing;

-- Auto-accept and trust between the two would accept a share before the scenario responds to it (a staging
-- account may have either), so both are off while loading and restored after.
create temp table seed_trust on commit drop as
select * from public.expense_share_trust
where (user_id, trusted_user_id) in ((current_setting('seed.subject')::uuid, current_setting('seed.partner')::uuid),
                                     (current_setting('seed.partner')::uuid, current_setting('seed.subject')::uuid));
delete from public.expense_share_trust t using seed_trust s where t.id = s.id;
select set_config('seed.auto_accept', coalesce(string_agg(id::text || '=' || auto_accept_expenses::text, ','), ''), true)
from public.profile where id in (current_setting('seed.subject')::uuid, current_setting('seed.partner')::uuid);
update public.profile set auto_accept_expenses = false
where id in (current_setting('seed.subject')::uuid, current_setting('seed.partner')::uuid) and auto_accept_expenses;

set local role authenticated;
select pg_temp.seed();
reset role;

update public.profile p set auto_accept_expenses = true
from unnest(string_to_array(nullif(current_setting('seed.auto_accept'), ''), ',')) kv
where p.id = split_part(kv, '=', 1)::uuid and split_part(kv, '=', 2) = 'true';
insert into public.expense_share_trust select * from seed_trust;
update public.profile set display_name = 'Maria Konstantynopolitańczykiewiczówna-Wiśniewska'
where id = current_setting('seed.subject')::uuid and current_setting('seed.scenario') = 'long-names';
