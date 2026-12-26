-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..4' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true),
  set_config('test.e',gen_random_uuid()::text,true),
  set_config('test.f',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'ai-followup-a@example.invalid'),
  (current_setting('test.b')::uuid,'ai-followup-b@example.invalid');
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
  values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),current_setting('test.a')::uuid,now());

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.save_expense(jsonb_build_object('id',current_setting('test.e'),'amount_minor',900,'currency','PLN','category','other',
  'merchant','Lego Store xyz12','spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
  jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',450),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',450))));
-- The friend suggests a different amount before the correction lands.
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select set_config('test.p',public.create_expense_edit_proposal(current_setting('test.e')::uuid,1,jsonb_build_object('amount_minor',1000,'currency','PLN',
  'category','other','merchant','Lego Store xyz12','spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
  jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',500),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',500))))::text,true);

select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ declare w uuid:=current_setting('test.e')::uuid; p public.expense_edit_proposal; begin
  assert public.correct_wallet_merchant(w,auth.uid(),'Lego Store xyz12','Lego Store',true);
  assert public.correct_wallet_category(w,auth.uid(),'other','shopping',true);
  assert public.revert_wallet_correction(w,'category');
  select * into p from public.expense_edit_proposal where id=current_setting('test.p')::uuid;
  assert p.status='pending' and p.base_version=(select version from public.expense where id=w),'Suggestion was left behind';
  assert p.merchant='Lego Store' and p.category='other','Suggestion would undo the corrections';
end $$;
select 'ok 1 - a pending suggestion follows AI corrections and their undo' as result;

select public.respond_to_edit_proposal(current_setting('test.p')::uuid,true);
do $$ begin
  assert (select amount_minor=1000 and merchant='Lego Store' from public.expense where id=current_setting('test.e')::uuid);
end $$;
select 'ok 2 - the suggestion can still be accepted' as result;

do $$ declare w uuid:=current_setting('test.e')::uuid; begin
  perform public.mark_expense_refunded(w,true,(select version from public.expense where id=w));
  assert not public.revert_wallet_correction(w,'merchant'),'A refunded expense was changed';
  assert (select merchant='Lego Store' from public.expense where id=w);
end $$;
select 'ok 3 - AI changes on a refunded expense cannot be undone' as result;
select public.save_expense(jsonb_build_object('id',current_setting('test.f'),'amount_minor',900,'currency','PLN','category','other',
  'merchant','Lego Store xyz12','spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
  jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',450),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',450))));
-- The friend suggests the very name the correction is about to choose.
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select set_config('test.q',public.create_expense_edit_proposal(current_setting('test.f')::uuid,1,jsonb_build_object('amount_minor',900,'currency','PLN',
  'category','other','merchant','Lego Store','spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
  jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',450),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',450))))::text,true);
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ declare w uuid:=current_setting('test.f')::uuid; begin
  assert public.correct_wallet_merchant(w,auth.uid(),'Lego Store xyz12','Lego Store',true);
  assert public.revert_wallet_correction(w,'merchant');
  assert (select merchant='Lego Store' from public.expense_edit_proposal where id=current_setting('test.q')::uuid),'The undo overwrote the suggested merchant';
end $$;
select 'ok 4 - an undo keeps what the friend suggested' as result;
rollback;
