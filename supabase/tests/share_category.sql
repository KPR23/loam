-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..6' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true),
 set_config('test.e',gen_random_uuid()::text,true),set_config('test.cat',gen_random_uuid()::text,true),
 set_config('test.mine',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'share-cat-a@example.invalid'),
 (current_setting('test.b')::uuid,'share-cat-b@example.invalid');
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
 values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),current_setting('test.a')::uuid,now());
select public.record_pro_entitlement(current_setting('test.a')::uuid,true,null);
create function pg_temp.expense() returns jsonb language sql as $$
  select jsonb_build_object('id',current_setting('test.e'),'amount_minor',900,'currency','PLN','category','dining',
    'spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
    jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',450),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',450)))
$$;
create function pg_temp.share_category(p_user text) returns public.expense_category language sql as $$
  select category from public.expense_share where expense_id=current_setting('test.e')::uuid and user_id=current_setting(p_user)::uuid
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.save_expense(pg_temp.expense());
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
do $$ declare denied boolean:=false; begin
 begin perform public.set_share_category(current_setting('test.e')::uuid,'groceries');
 exception when others then denied:=true; end;
 assert denied,'A share was filed before it was accepted';
end $$;
select public.respond_to_expense_share(current_setting('test.e')::uuid,'accept');
do $$ begin assert pg_temp.share_category('test.b') is null,'Accepting filed the share'; end $$;
select public.set_share_category(current_setting('test.e')::uuid,'groceries');
do $$ begin
 assert pg_temp.share_category('test.b')='groceries','The share was not filed';
 assert (select category='dining' from public.expense where id=current_setting('test.e')::uuid),'The expense category changed';
 assert (select version=1 from public.expense where id=current_setting('test.e')::uuid),'Filing a share edited the expense';
end $$;
select 'ok 1 - a participant files their own share without touching the expense' as result;

select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ declare denied boolean:=false; begin
 begin perform public.set_share_category(current_setting('test.e')::uuid,'travel');
 exception when others then denied:=true; end;
 assert denied,'The creator filed a share instead of editing the expense';
end $$;
select 'ok 2 - the creator keeps the expense category' as result;

-- The creator's edit keeps the participant's own category.
select public.save_expense(pg_temp.expense()||'{"category":"health","title":"Dinner"}',1);
do $$ begin assert pg_temp.share_category('test.b')='groceries','An edit reset the participant''s category'; end $$;
select 'ok 3 - an edit keeps each person''s category' as result;

select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
do $$ declare denied boolean:=false; begin
 begin perform public.save_custom_category(current_setting('test.mine')::uuid,'Cafes','cup.and.saucer.fill','8B5E3C');
 exception when others then denied:=true; end;
 assert denied,'A free account created a category';
end $$;
reset role;
select public.record_pro_entitlement(current_setting('test.b')::uuid,true,null);
set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.save_custom_category(current_setting('test.mine')::uuid,'Cafes','cup.and.saucer.fill','8B5E3C');
select public.set_share_category(current_setting('test.e')::uuid,'other',current_setting('test.mine')::uuid);
do $$ begin
 assert not public.set_share_category(current_setting('test.e')::uuid,'travel',null,true),'Background filing overwrote a choice';
 assert (select custom_category_id=current_setting('test.mine')::uuid from public.expense_share
   where expense_id=current_setting('test.e')::uuid and user_id=current_setting('test.b')::uuid),'A skipped filing changed the share';
end $$;
do $$ declare denied boolean:=false; begin
 assert (select custom_category_id=current_setting('test.mine')::uuid from public.expense_share
   where expense_id=current_setting('test.e')::uuid and user_id=current_setting('test.b')::uuid),'Custom category not filed';
 begin perform public.set_share_category(current_setting('test.e')::uuid,'dining',current_setting('test.mine')::uuid);
 exception when others then denied:=true; end;
 assert denied,'A custom category was filed under a built-in one';
 perform public.delete_custom_category(current_setting('test.mine')::uuid);
 assert pg_temp.share_category('test.b')='other' and not exists(select 1 from public.expense_share where custom_category_id is not null),
   'Deleting a category left shares in it';
end $$;
select 'ok 4 - a Pro member files a share under their own category' as result;
select 'ok 5 - background filing never overwrites a choice' as result;

-- Filing a share is recorded in the filer's own history only: assigned the first time, changed after that,
-- nothing when the category stays the same.
do $$ declare e uuid:=current_setting('test.e')::uuid; begin
 assert (select count(*)=2 from public.expense_activity(e) where kind='share_category_changed'),'Filing was not recorded once per change';
 assert exists(select 1 from public.expense_activity(e) where kind='share_category_changed'
   and previous_category_label is null and category_label='groceries'),'The first filing has a previous category';
 assert exists(select 1 from public.expense_activity(e) where kind='share_category_changed'
   and previous_category_label='groceries' and category_label='Cafes'),'The change does not name both categories';
 perform public.set_share_category(e,'other');
 assert (select count(*)=2 from public.expense_activity(e) where kind='share_category_changed'),'Filing the same category was recorded';
end $$;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin
 assert not exists(select 1 from public.expense_activity(current_setting('test.e')::uuid) where kind='share_category_changed'),
   'The creator sees the participant''s filing';
end $$;
select 'ok 6 - filing a share is recorded for the filer only' as result;
rollback;
