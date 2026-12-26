-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..2' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true),
  set_config('test.e',gen_random_uuid()::text,true),set_config('test.f',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'cleanup-a@example.invalid'),
  (current_setting('test.b')::uuid,'cleanup-b@example.invalid');
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
  values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),current_setting('test.a')::uuid,now());
select public.record_pro_entitlement(current_setting('test.b')::uuid,true,null);

-- A shares one expense with B, and B shares one with A. Neither is answered.
set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.save_expense(jsonb_build_object('id',current_setting('test.e'),'amount_minor',1000,'currency','PLN','category','dining','title','Diner',
  'spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
  jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',500),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',500))));
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.save_expense(jsonb_build_object('id',current_setting('test.f'),'amount_minor',800,'currency','PLN','category','dining','title','Lunch',
  'spent_at',current_date,'paid_by',current_setting('test.b'),'shares',jsonb_build_array(
  jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',400),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',400))));
-- B also suggests an edit to A's expense.
select public.create_expense_edit_proposal(current_setting('test.e')::uuid,1,jsonb_build_object('amount_minor',1000,'currency','PLN','category','dining','title','Dinner',
  'spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
  jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',500),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',500))));
reset role;

select public.redact_account_data(current_setting('test.b')::uuid);
do $$ declare b uuid:=current_setting('test.b')::uuid; begin
  assert not exists(select 1 from public.expense_share where status='pending'
    and expense_id in (current_setting('test.e')::uuid,current_setting('test.f')::uuid)),'Shares are still waiting';
  assert (select status from public.expense_share where expense_id=current_setting('test.e')::uuid and user_id=b)='rejected';
  assert not exists(select 1 from public.expense_edit_proposal where proposed_by=b and status='pending'),'Suggestion is still waiting';
end $$;
select 'ok 1 - deleting an account answers what was waiting on it' as result;

do $$ declare b uuid:=current_setting('test.b')::uuid; begin
  assert not exists(select 1 from private.pro_entitlement where account_id=b),'Entitlement survived deletion';
  perform public.record_pro_entitlement(b,true,null);
  assert not exists(select 1 from private.pro_entitlement where account_id=b),'A late webhook recreated the entitlement';
end $$;
select 'ok 2 - deleting an account drops its Pro entitlement for good' as result;
rollback;
