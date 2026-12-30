-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..7' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.c',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true),
 set_config('test.e',gen_random_uuid()::text,true),set_config('test.solo',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'icons-a@example.invalid'),
 (current_setting('test.b')::uuid,'icons-b@example.invalid'),(current_setting('test.c')::uuid,'icons-c@example.invalid');
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
 values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),current_setting('test.a')::uuid,now()),
 (least(current_setting('test.a')::uuid,current_setting('test.c')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.c')::uuid),current_setting('test.a')::uuid,now());

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin assert public.app_icon_progress()=0,'A new account does not start at zero'; end $$;
select public.save_expense(jsonb_build_object('id',current_setting('test.solo'),'amount_minor',500,'currency','PLN','category','dining','title','Coffee',
  'spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',500))));
select public.save_expense(jsonb_build_object('id',current_setting('test.e'),'amount_minor',1000,'currency','PLN','category','dining','title','Diner',
  'spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
  jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',500),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',500))));
do $$ begin assert public.app_icon_progress()=2,'Own expenses were not each counted once'; end $$;
select 'ok 1 - an expense counts once for the person who added it' as result;

select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
do $$ begin assert public.app_icon_progress()=0,'A share waiting for an answer counted'; end $$;
select public.respond_to_expense_share(current_setting('test.e')::uuid,'accept');
do $$ begin assert public.app_icon_progress()=1,'An accepted share did not count'; end $$;
select 'ok 2 - taking part counts once accepted' as result;

select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
delete from public.expense where id=current_setting('test.solo')::uuid;
do $$ begin
 assert not exists(select 1 from public.expense where id=current_setting('test.solo')::uuid),'Fixture expense was not deleted';
 assert public.app_icon_progress()=2,'Deleting an expense took progress away';
end $$;
select 'ok 3 - progress never goes down' as result;

-- Added and deleted, or accepted and taken away, without the app asking for the count in between.
delete from public.expense where id=current_setting('test.e')::uuid;
do $$ declare v_id uuid; begin
 for i in 1..3 loop
  v_id:=gen_random_uuid();
  perform public.save_expense(jsonb_build_object('id',v_id,'amount_minor',500,'currency','PLN','category','dining','title','Coffee',
    'spent_at',current_date,'paid_by',auth.uid(),'shares',jsonb_build_array(jsonb_build_object('user_id',auth.uid(),'amount_minor',500))));
 end loop;
 delete from public.expense where created_by=auth.uid();
 assert not exists(select 1 from public.expense where created_by=auth.uid()),'Fixture expenses were not deleted';
 assert public.app_icon_progress()=3,'A count reached between two checks was lost';
end $$;
reset role;
do $$ begin assert (select count(*) from private.app_icon_progress where user_id=current_setting('test.a')::uuid)=1,'Lower counts were not removed'; end $$;
set local role authenticated;
select 'ok 4 - deleting an expense records the count reached before it' as result;

do $$ declare v_ids uuid[]:=array[gen_random_uuid(),gen_random_uuid()]; v_id uuid; begin
 perform set_config('request.jwt.claim.sub',current_setting('test.a'),true);
 foreach v_id in array v_ids loop
  perform public.save_expense(jsonb_build_object('id',v_id,'amount_minor',1000,'currency','PLN','category','dining','title','Diner',
    'spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
    jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',500),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',500))));
 end loop;
 perform set_config('request.jwt.claim.sub',current_setting('test.b'),true);
 foreach v_id in array v_ids loop perform public.respond_to_expense_share(v_id,'accept'); end loop;
 -- A higher amount asks B again, and the other expense goes away.
 perform set_config('request.jwt.claim.sub',current_setting('test.a'),true);
 perform public.save_expense(jsonb_build_object('id',v_ids[1],'amount_minor',1200,'currency','PLN','category','dining','title','Diner',
    'spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
    jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',500),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',700))),
    (select version from public.expense where id=v_ids[1]));
 delete from public.expense where id=v_ids[2];
 perform set_config('request.jwt.claim.sub',current_setting('test.b'),true);
 assert (select status from public.expense_share where expense_id=v_ids[1] and user_id=auth.uid())='pending','Fixture share is still accepted';
 assert public.app_icon_progress()=2,'Accepted shares were lost when the other person changed them';
end $$;
select 'ok 5 - someone else changing or deleting an expense takes nothing away' as result;

-- Someone else can name C as the person who paid, which says nothing until C agrees.
do $$ declare v_id uuid:=gen_random_uuid(); begin
 perform set_config('request.jwt.claim.sub',current_setting('test.a'),true);
 perform public.save_expense(jsonb_build_object('id',v_id,'amount_minor',1000,'currency','PLN','category','dining','title','Diner',
   'spent_at',current_date,'paid_by',current_setting('test.c'),'shares',jsonb_build_array(
   jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',500),jsonb_build_object('user_id',current_setting('test.c'),'amount_minor',500))));
 perform set_config('request.jwt.claim.sub',current_setting('test.c'),true);
 assert (select status from public.expense_share where expense_id=v_id and user_id=auth.uid())='pending','Fixture payer share is not pending';
 assert public.app_icon_progress()=0,'Paying counted before the payer accepted';
 perform public.respond_to_expense_share(v_id,'reject');
 assert public.app_icon_progress()=0,'Paying counted after the payer rejected';
end $$;
reset role;
select 'ok 6 - being named as the payer counts only once accepted' as result;

update public.profile set deleted_at=now() where id=current_setting('test.a')::uuid;
do $$ begin
 assert not exists(select 1 from private.app_icon_progress where user_id=current_setting('test.a')::uuid),'A closed account kept its progress';
 assert not has_function_privilege('anon','public.app_icon_progress()','EXECUTE'),'Signed-out callers can run it';
 assert not has_table_privilege('authenticated','private.app_icon_progress','SELECT'),'Clients can read the table';
end $$;
select 'ok 7 - closing the account clears it, and only the function is exposed' as result;
rollback;
