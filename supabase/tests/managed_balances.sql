-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..6' as plan;
select set_config('test.'||k,gen_random_uuid()::text,true) from unnest(array['a','b','e1','e2','e3','e4']) k;
insert into auth.users(id,email) select current_setting('test.'||k)::uuid,'managed-'||k||'@example.invalid' from unnest(array['a','b']) k;
update public.profile set display_name='Ben' where id=current_setting('test.b')::uuid;
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),
  current_setting('test.a')::uuid,now());
select public.record_pro_entitlement(current_setting('test.a')::uuid,true,null);

create function pg_temp.payload(p_id text,p_paid_by text,p_people text[],p_each integer) returns jsonb language sql as $$
  select jsonb_build_object('id',current_setting('test.'||p_id),'currency','PLN','category','dining','title',p_id,'spent_at',current_date,
    'paid_by',current_setting('test.'||p_paid_by),'amount_minor',p_each*cardinality(p_people),
    'shares',(select jsonb_agg(jsonb_build_object('user_id',current_setting('test.'||k),'amount_minor',p_each)) from unnest(p_people) k))
$$;
create function pg_temp.managed() returns text language sql as $$
  select string_agg(from_name||' > '||to_name||' '||amount_minor,', ') from public.managed_balances()
$$;

-- a added Zosia and Ola. Ben pays for himself, a and Zosia.
set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select set_config('test.p',(select user_id::text from public.create_placeholder_friend('Zosia')),true);
select set_config('test.q',(select user_id::text from public.create_placeholder_friend('Ola')),true);
select public.save_expense(pg_temp.payload('e1','b',array['a','b','p'],3000));
do $$ begin assert pg_temp.managed() is null,'Counted before the payer accepted'; end $$;
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.respond_to_expense_share(current_setting('test.e1')::uuid,'accept');
do $$ begin assert not exists(select 1 from public.managed_balances()),'Someone else''s person listed for Ben'; end $$;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin
 assert pg_temp.managed()='Zosia > Ben 3000','Owner does not see what Zosia owes Ben';
 assert (select count(*) from public.balance_snapshot())=1,'It leaked into the owner''s own balances';
end $$;
select 'ok 1 - the owner sees what their person owes someone else' as result;

select public.save_expense(pg_temp.payload('e2','p',array['a','q','p'],500));
do $$ begin assert pg_temp.managed()='Zosia > Ben 3000','A balance nobody can settle is listed'; end $$;
select 'ok 2 - balances with the owner or between their people are left out' as result;

-- Ben marks part of it as paid.
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.create_received_repayment(current_setting('test.p')::uuid,1000,'PLN','secret note',current_date,gen_random_uuid());
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin
 assert pg_temp.managed()='Zosia > Ben 2000','Repayment not subtracted';
 assert (select array_agg(kind||actor_name||recipient_name||affected_share_minor||expense_title) from public.activity_page() where kind like '%repayment%')
   =array['managed_repayment_receivedBenZosia1000Repayment'],'Owner not told, told twice or shown the note';
end $$;
select 'ok 3 - the owner is told about the repayment' as result;

-- Zosia pays next, so Ben ends up owing her.
select public.save_expense(pg_temp.payload('e3','p',array['a','b','p'],3500));
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.respond_to_expense_share(current_setting('test.e3')::uuid,'accept');
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin assert pg_temp.managed()='Ben > Zosia 1500','Direction did not flip'; end $$;
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.create_repayment(current_setting('test.p')::uuid,1500,'PLN',null,current_date,gen_random_uuid());
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin
 assert pg_temp.managed() is null,'Settled balance still listed';
 assert exists(select 1 from public.activity_page() where kind='managed_repayment_recorded' and recipient_name='Zosia'),'Owner not told Ben paid';
end $$;
select 'ok 4 - it works in both directions' as result;

-- Settling with the owner by removing Zosia is the owner's own act, so it adds no event for them.
select public.remove_connection(current_setting('test.p')::uuid);
do $$ begin
 assert (select count(*) from public.activity_page() where kind like 'managed%')=2,'The owner was told about their own settlement';
end $$;
reset role;
do $$ begin
 assert private.notification_category('managed_repayment_received')='repayments','Wrong notification switch';
end $$;
select 'ok 5 - only repayments by others notify the owner' as result;

-- Ola still owes the removed Zosia for e2. Ben owes Ola until his account is deleted.
set local role authenticated;
do $$ begin assert pg_temp.managed() is null,'Removing one of two people listed what they owe each other'; end $$;
select public.save_expense(pg_temp.payload('e4','q',array['a','b','q'],700));
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.respond_to_expense_share(current_setting('test.e4')::uuid,'accept');
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin assert pg_temp.managed()='Ben > Ola 700','The remaining person''s balance is missing'; end $$;
reset role;
update public.profile set deleted_at=now() where id=current_setting('test.b')::uuid;
set local role authenticated;
do $$ begin assert pg_temp.managed() is null,'A balance with a deleted account is listed'; end $$;
reset role;
select 'ok 6 - nothing is listed with removed people or deleted accounts' as result;
rollback;
