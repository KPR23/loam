-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..4' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.w',gen_random_uuid()::text,true),
 set_config('test.cat',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'category-ai@example.invalid');
insert into public.custom_category(id,owner_id,name,symbol,color_hex)
 values(current_setting('test.cat')::uuid,current_setting('test.a')::uuid,'Coffee','cup.and.saucer','8B5A2B');

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.save_expense(jsonb_build_object('id',current_setting('test.w'),'amount_minor',800,'currency','PLN','category','other',
 'spent_at',current_date,'paid_by',auth.uid(),'merchant','Cafe xyz234',
 'shares',jsonb_build_array(jsonb_build_object('user_id',auth.uid(),'amount_minor',800))));

-- The merchant and then the category are corrected, each once.
do $$ declare w uuid:=current_setting('test.w')::uuid; begin
 assert public.correct_wallet_merchant(w,auth.uid(),'Cafe xyz234','Cafe',true);
 assert not public.correct_wallet_category(w,auth.uid(),'groceries','dining',true),'Applied over a different category';
 assert public.correct_wallet_category(w,auth.uid(),'other','dining',true),'Category not corrected after the merchant';
 assert (select category='dining' and category_corrected_by_ai and version=3 and ai_corrections=2 from public.expense where id=w);
 assert not public.correct_wallet_category(w,auth.uid(),'dining','shopping',true),'Corrected twice';
 assert (select count(*)=1 from public.expense_activity(w) where kind='wallet_category_corrected'
  and previous_category_label='other' and category_label='dining' and used_apple_intelligence),'Category missing from history';
end $$;
select 'ok 1 - the category is corrected once, after the merchant' as result;

-- A revert puts back the previous value, drops the label and ends AI changes.
do $$ declare w uuid:=current_setting('test.w')::uuid; begin
 assert public.revert_wallet_correction(w,'category');
 assert (select category='other' and not category_corrected_by_ai from public.expense where id=w),'Not reverted';
 assert not public.revert_wallet_correction(w,'category'),'Reverted twice';
 assert (select merchant='Cafe' and merchant_corrected_by_ai from public.expense where id=w),'Revert touched the merchant';
 assert not public.correct_wallet_merchant(w,auth.uid(),'Cafe','CAFE',true),'The merchant was corrected twice';
 assert public.revert_wallet_correction(w,'merchant'),'The merchant could not be reverted';
 assert (select merchant='Cafe xyz234' and not merchant_corrected_by_ai from public.expense where id=w);
end $$;
select 'ok 2 - reverting ends AI changes' as result;

-- A manual edit clears the label, so there is nothing to revert.
select set_config('test.m',gen_random_uuid()::text,true);
select public.save_expense(jsonb_build_object('id',current_setting('test.m'),'amount_minor',800,'currency','PLN','category','other',
 'spent_at',current_date,'paid_by',auth.uid(),'merchant','Bar',
 'shares',jsonb_build_array(jsonb_build_object('user_id',auth.uid(),'amount_minor',800))));
do $$ declare m uuid:=current_setting('test.m')::uuid; begin
 assert public.correct_wallet_category(m,auth.uid(),'other','dining',true);
 assert (select category_corrected_by_ai from public.expense where id=m),'The AI label was not set';
end $$;
select public.save_expense(jsonb_build_object('id',current_setting('test.m'),'amount_minor',800,'currency','PLN','category','shopping',
 'spent_at',current_date,'paid_by',auth.uid(),'merchant','Bar',
 'shares',jsonb_build_array(jsonb_build_object('user_id',auth.uid(),'amount_minor',800))),(select version from public.expense where id=current_setting('test.m')::uuid));
do $$ declare m uuid:=current_setting('test.m')::uuid; begin
 assert (select category='shopping' and not category_corrected_by_ai from public.expense where id=m),'A manual edit kept the AI label';
 assert not public.revert_wallet_correction(m,'category'),'Reverted over a manual edit';
end $$;
select 'ok 3 - a manual edit clears the AI label' as result;

-- A custom category can be the answer, and reverting restores the previous custom one.
select public.save_expense(jsonb_build_object('id',gen_random_uuid(),'amount_minor',100,'currency','PLN','category','other',
 'spent_at',current_date,'paid_by',auth.uid(),'merchant','Kawa',
 'shares',jsonb_build_array(jsonb_build_object('user_id',auth.uid(),'amount_minor',100))));
do $$ declare w uuid:=(select id from public.expense where merchant='Kawa'); begin
 assert public.correct_wallet_category(w,auth.uid(),'other',current_setting('test.cat'),true);
 assert (select custom_category_id=current_setting('test.cat')::uuid and category='other' from public.expense where id=w);
 assert (select category_label='Coffee' from public.expense_activity(w) where kind='wallet_category_corrected');
 assert public.revert_wallet_correction(w,'category');
 assert (select custom_category_id is null from public.expense where id=w);
end $$;
select 'ok 4 - custom categories work' as result;
rollback;
