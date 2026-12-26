-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..3' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true),
 set_config('test.e',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'ai-shared-a@example.invalid'),
 (current_setting('test.b')::uuid,'ai-shared-b@example.invalid');
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
 values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),current_setting('test.a')::uuid,now());

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.save_expense(jsonb_build_object('id',current_setting('test.e'),'amount_minor',900,'currency','PLN','category','other',
 'merchant','Lego Store xyz12','spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
 jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',450),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',450))));

-- Splitting it again right after paying (an edit that leaves merchant and category alone) doesn't stop it.
select public.save_expense(jsonb_build_object('id',current_setting('test.e'),'amount_minor',900,'currency','PLN','category','other',
 'merchant','Lego Store xyz12','note','gift','spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
 jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',450),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',450))),
 (select version from public.expense where id=current_setting('test.e')::uuid));

-- A shared expense is corrected like any other, and the other person sees the same title.
do $$ declare w uuid:=current_setting('test.e')::uuid; begin
 assert public.correct_wallet_merchant(w,auth.uid(),'Lego Store xyz12','Lego Store',true),'Shared expense not corrected';
 assert public.correct_wallet_category(w,auth.uid(),'other','shopping',true),'Shared category not corrected';
 assert (select merchant='Lego Store' and category='shopping' and version=4 from public.expense where id=w);
end $$;
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
do $$ begin
 assert (select merchant='Lego Store' from public.expense where id=current_setting('test.e')::uuid),'The other person sees the old title';
end $$;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select 'ok 1 - AI corrects a shared expense' as result;

-- Undoing is recorded in the history.
do $$ declare w uuid:=current_setting('test.e')::uuid; begin
 assert public.revert_wallet_correction(w,'merchant');
 assert public.revert_wallet_correction(w,'category');
 assert (select previous_expense_title='Lego Store' and expense_title='Lego Store xyz12'
  from public.expense_activity(w) where kind='wallet_merchant_reverted'),'Title undo missing from history';
 assert (select previous_category_label='shopping' and category_label='other'
  from public.expense_activity(w) where kind='wallet_category_reverted'),'Category undo missing from history';
end $$;
select 'ok 2 - undoing an AI change is in the history' as result;

-- An edit records what changed, including the split with names.
select public.save_expense(jsonb_build_object('id',current_setting('test.e'),'amount_minor',1000,'currency','PLN','category','other',
 'merchant','Lego Store xyz12','spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
 jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',500),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',500))),
 (select version from public.expense where id=current_setting('test.e')::uuid));
do $$ declare w uuid:=current_setting('test.e')::uuid; c jsonb; begin
 select changes into c from public.expense_activity(w) e where kind='edited'
  and exists(select 1 from jsonb_array_elements(e.changes) x where x->>'field'='amount') limit 1;
 assert c is not null,'No changes recorded';
 assert exists(select 1 from jsonb_array_elements(c) x where x->>'field'='amount' and (x->>'from')::int=900 and (x->>'to')::int=1000),'Amount change missing';
 assert exists(select 1 from jsonb_array_elements(c) x where x->>'field'='split' and (x->'to'->0->>'name') is not null),'Split change missing';
 assert not exists(select 1 from jsonb_array_elements(c) x where x->>'field'='title'),'Unchanged title listed';
end $$;
select 'ok 3 - an edit records its changes' as result;
rollback;
