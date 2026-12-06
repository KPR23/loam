-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..6' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true),
 set_config('test.e',gen_random_uuid()::text,true),set_config('test.wallet',gen_random_uuid()::text,true),
 set_config('test.rule',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'merchant-a@example.invalid'),
 (current_setting('test.b')::uuid,'merchant-b@example.invalid');
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
 values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),current_setting('test.a')::uuid,now());
-- A paid 900 at Biedronka, split with B. Callers override fields.
create function pg_temp.expense(p_changes jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('id',current_setting('test.e'),'amount_minor',900,'currency','PLN','category','groceries',
    'merchant','Biedronka','spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
    jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',450),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',450)))||p_changes
$$;
create function pg_temp.merchant() returns text language sql as $$
  select merchant from public.expense where id=current_setting('test.e')::uuid
$$;
create function pg_temp.version() returns bigint language sql as $$
  select version from public.expense where id=current_setting('test.e')::uuid
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.save_expense(pg_temp.expense('{"merchant":"  Biedronka "}'));
do $$ begin
 assert pg_temp.merchant()='Biedronka','Merchant not trimmed';
 assert (select expense_title='Biedronka' from public.expense_activity(current_setting('test.e')::uuid) where kind='shared'),
  'Activity without a title doesn''t name the merchant';
end $$;
select public.save_expense(pg_temp.expense('{"title":"Zakupy"}')-'merchant',pg_temp.version());
do $$ begin
 assert pg_temp.merchant()='Biedronka','An older client cleared the merchant';
 assert (select title='Zakupy' from public.expense where id=current_setting('test.e')::uuid),'Title not saved';
end $$;
select public.save_expense(pg_temp.expense('{"merchant":" "}'),pg_temp.version());
do $$ begin assert pg_temp.merchant() is null,'A blank merchant was kept'; end $$;
select 'ok 1 - the merchant is trimmed, kept without its key, and cleared when blank' as result;

select public.save_expense(pg_temp.expense(),pg_temp.version());
do $$ begin
 assert (select array_agg(s.id)=array[current_setting('test.e')::uuid] from public.search_expenses('biedr') as s(id)),'Search misses the merchant';
 assert (select title='Biedronka' from public.balance_history(current_setting('test.b')::uuid) where id=current_setting('test.e')::uuid),
  'Balance history doesn''t name the merchant';
end $$;
select 'ok 2 - search and balance history use the merchant' as result;

-- B's suggestion from an older app version has no merchant key and keeps the merchant; a newer one changes it.
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select set_config('test.p1',public.create_expense_edit_proposal(current_setting('test.e')::uuid,pg_temp.version(),
 pg_temp.expense('{"title":"Weekly shop"}')-'id'-'merchant')::text,true);
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.respond_to_edit_proposal(current_setting('test.p1')::uuid,true);
do $$ begin assert pg_temp.merchant()='Biedronka','An older suggestion cleared the merchant'; end $$;
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select set_config('test.p2',public.create_expense_edit_proposal(current_setting('test.e')::uuid,pg_temp.version(),
 pg_temp.expense('{"merchant":"Lidl"}')-'id')::text,true);
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.respond_to_edit_proposal(current_setting('test.p2')::uuid,true);
do $$ begin assert pg_temp.merchant()='Lidl','Accepting a new merchant didn''t change it'; end $$;
select 'ok 3 - suggestions keep the merchant unless they change it' as result;

select public.save_expense(jsonb_build_object('id',current_setting('test.wallet'),'amount_minor',800,'currency','PLN','category','transport',
 'spent_at',current_date,'paid_by',auth.uid(),'merchant','Orlen xyz234',
 'shares',jsonb_build_array(jsonb_build_object('user_id',auth.uid(),'amount_minor',800))));
do $$ declare w uuid:=current_setting('test.wallet')::uuid; begin
 assert not public.correct_wallet_merchant(w,auth.uid(),'Wrong name','Orlen');
 assert public.correct_wallet_merchant(w,auth.uid(),'Orlen xyz234','Orlen',true);
 assert (select merchant='Orlen' and title is null and version=2 and merchant_corrected_by_ai from public.expense where id=w),'Merchant not corrected';
 assert not public.correct_wallet_merchant(w,auth.uid(),'Orlen','ORLEN'),'A late correction applied';
 assert (select count(*)=1 from public.expense_activity(w) where kind='wallet_merchant_corrected'
  and previous_expense_title='Orlen xyz234' and expense_title='Orlen' and used_apple_intelligence),'Correction missing from history';
end $$;
select 'ok 4 - Apple Pay corrects the merchant once and records it' as result;

do $$ declare w uuid:=current_setting('test.wallet')::uuid; begin
 perform public.save_expense(jsonb_build_object('id',w,'amount_minor',800,'currency','PLN','category','transport',
  'spent_at',current_date,'paid_by',auth.uid(),'title','Fuel','merchant','Orlen',
  'shares',jsonb_build_array(jsonb_build_object('user_id',auth.uid(),'amount_minor',800))),2);
 assert (select merchant_corrected_by_ai from public.expense where id=w),'Adding a title dropped the merchant''s label';
 perform public.save_expense(jsonb_build_object('id',w,'amount_minor',800,'currency','PLN','category','transport',
  'spent_at',current_date,'paid_by',auth.uid(),'title','Fuel','merchant','Orlen Station',
  'shares',jsonb_build_array(jsonb_build_object('user_id',auth.uid(),'amount_minor',800))),3);
 assert not (select merchant_corrected_by_ai from public.expense where id=w),'A renamed merchant kept the AI label';
end $$;
select 'ok 5 - the AI label follows the corrected merchant' as result;

select public.save_recurring_rule(jsonb_build_object('id',current_setting('test.rule'),'amount_minor',100,'currency','PLN','category','entertainment',
 'merchant','Netflix','paid_by',current_setting('test.a'),'shares',jsonb_build_array(jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',100)),
 'interval_unit','day','interval_count',1,'start_date',current_date-1,'next_occurrence',current_date-1));
select public.save_recurring_rule(jsonb_build_object('id',current_setting('test.rule'),'amount_minor',100,'currency','PLN','category','entertainment',
 'paid_by',current_setting('test.a'),'shares',jsonb_build_array(jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',100)),
 'interval_unit','day','interval_count',1,'start_date',current_date-1,'next_occurrence',current_date-1),1);
select public.materialize_recurring_rules(current_date);
do $$ begin
 assert (select merchant='Netflix' from public.recurring_rule where id=current_setting('test.rule')::uuid),'An older client cleared the rule''s merchant';
 assert (select count(*)=2 and bool_and(merchant='Netflix') from public.expense where recurring_id=current_setting('test.rule')::uuid),
  'Occurrences lost the rule''s merchant';
end $$;
select 'ok 6 - recurring expenses keep the merchant' as result;
rollback;
