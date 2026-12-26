-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..4' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true),
  set_config('test.c',gen_random_uuid()::text,true),set_config('test.e',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'shared-owner@example.invalid'),
  (current_setting('test.b')::uuid,'shared-friend@example.invalid'),(current_setting('test.c')::uuid,'shared-stranger@example.invalid');
update public.profile set display_name='Anna' where id=current_setting('test.a')::uuid;
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),
  current_setting('test.a')::uuid,now());
select public.record_pro_entitlement(current_setting('test.a')::uuid,true,null);

-- Anna splits with a friend and with Zosia, who has no account and only Anna's connection.
set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select set_config('test.p',(select user_id::text from public.create_placeholder_friend('Zosia')),true);
select public.save_expense(jsonb_build_object('id',current_setting('test.e'),'amount_minor',900,'currency','PLN','category','dining','title','Dinner',
 'spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
 jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',300),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',300),
 jsonb_build_object('user_id',current_setting('test.p'),'amount_minor',300))));

select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
do $$ begin
 assert not exists(select 1 from public.list_connections() where user_id=current_setting('test.p')::uuid),'Zosia became the friend''s connection';
 assert (select array_agg(display_name order by display_name) from public.list_shared_people())=array['Anna','Zosia'],'Co-participants not named';
end $$;
select 'ok 1 - a participant sees the name of someone only the creator is connected to' as result;

select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.rename_placeholder_friend(current_setting('test.p')::uuid,'Zofia');
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
do $$ begin
 assert (select display_name from public.list_shared_people() where user_id=current_setting('test.p')::uuid)='Zofia','Rename did not reach the other participant';
end $$;
select 'ok 2 - a rename reaches every participant' as result;

select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.remove_connection(current_setting('test.p')::uuid);
do $$ begin
 assert (select display_name from public.list_shared_people() where user_id=current_setting('test.p')::uuid)='Zofia','A removed person lost their name in old expenses';
end $$;
select 'ok 3 - a removed person keeps their name in old expenses' as result;

select set_config('request.jwt.claim.sub',current_setting('test.c'),true);
do $$ begin
 assert not exists(select 1 from public.list_shared_people()),'Someone outside the expense sees its people';
end $$;
reset role;
select 'ok 4 - only participants see the names' as result;
rollback;
