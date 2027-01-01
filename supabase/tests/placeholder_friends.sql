-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..7' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.e',gen_random_uuid()::text,true),
  set_config('test.f',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'placeholder-owner@example.invalid'),
  (current_setting('test.f')::uuid,'placeholder-free@example.invalid');
-- Adding people without an account needs Pro.
select public.record_pro_entitlement(current_setting('test.a')::uuid,true,null);

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select set_config('test.p',(select user_id::text from public.create_placeholder_friend('  Zosia  ')),true);
do $$ begin
 assert (select display_name from public.profile where id=current_setting('test.p')::uuid)='Zosia','Name not stored trimmed';
 assert (select managed_by from public.profile where id=current_setting('test.p')::uuid)=current_setting('test.a')::uuid,'Owner not recorded';
 assert exists(select 1 from public.list_connections() where user_id=current_setting('test.p')::uuid),'Placeholder not listed as a friend';
 assert exists(select 1 from public.list_placeholder_friends() where user_id=current_setting('test.p')::uuid),'Placeholder not labelled';
end $$;
select 'ok 1 - a placeholder is a named friend owned by its creator' as result;

select public.save_expense(jsonb_build_object('id',current_setting('test.e'),'amount_minor',1000,'currency','PLN','category','dining','title','Diner',
 'spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
 jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',500),jsonb_build_object('user_id',current_setting('test.p'),'amount_minor',500))));
do $$ begin
 assert (select status from public.expense_share where expense_id=current_setting('test.e')::uuid and user_id=current_setting('test.p')::uuid)='accepted','Placeholder share waited for an answer';
 assert (select amount_minor from public.balance_snapshot() where person_id=current_setting('test.p')::uuid)=500,'Balance with the placeholder missing';
end $$;
select 'ok 2 - expenses split with a placeholder are accepted at once' as result;

select public.rename_placeholder_friend(current_setting('test.p')::uuid,'  Zofia ');
do $$ begin
 assert (select display_name from public.list_connections() where user_id=current_setting('test.p')::uuid)='Zofia','Rename not stored trimmed';
end $$;

-- Back on Free: the placeholder stays, fills the one free place and can still be renamed.
reset role;
select public.record_pro_entitlement(current_setting('test.a')::uuid,false,null);
set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.rename_placeholder_friend(current_setting('test.p')::uuid,'Zosia');
do $$ begin
 assert exists(select 1 from public.list_placeholder_friends() where user_id=current_setting('test.p')::uuid),'Placeholder lost when Pro ended';
 assert (select display_name from public.list_connections() where user_id=current_setting('test.p')::uuid)='Zosia','A free account could not rename';
end $$;
select 'ok 3 - the owner renames a placeholder on any plan, and it stays on Free' as result;

do $$ begin
 begin
  perform public.create_placeholder_friend('Kuba');
  assert false,'A free account added a second person';
 exception when raise_exception then
  assert sqlerrm='People without an account need Loam Pro','Unexpected error: '||sqlerrm;
 end;
end $$;
select set_config('request.jwt.claim.sub',current_setting('test.f'),true);
do $$ begin
 assert (select code is not null from public.create_connection_invitation()),'A free account with nobody got no code';
 assert (select count(*) from public.create_placeholder_friend('Ola'))=1,'A free account could not add its one person';
 assert not exists(select 1 from public.active_connection_invitation()),'A code made earlier still adds a second person';
end $$;
select 'ok 4 - Free includes one person without an account' as result;

select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin
 assert (select error_code='pro_required' from public.create_connection_invitation()),'Placeholder left the free place open';
end $$;
select 'ok 5 - a placeholder fills the free connection' as result;

reset role;
select public.record_pro_entitlement(current_setting('test.f')::uuid,true,null);
set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.f'),true);
do $$ begin
 begin
  perform public.rename_placeholder_friend(current_setting('test.p')::uuid,'Mine now');
  assert false,'Another account renamed a placeholder it does not own';
 exception when raise_exception then
  assert sqlerrm='Friend not found','Unexpected error: '||sqlerrm;
 end;
end $$;
select 'ok 6 - only the owner can rename a placeholder' as result;

select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.remove_connection(current_setting('test.p')::uuid);
do $$ begin
 assert not exists(select 1 from public.balance_snapshot()),'Removing a placeholder left a balance';
 assert not exists(select 1 from public.list_connections() where user_id=current_setting('test.p')::uuid),'Removed placeholder still listed';
end $$;
reset role;
select 'ok 7 - removing a placeholder settles and hides it' as result;
rollback;
