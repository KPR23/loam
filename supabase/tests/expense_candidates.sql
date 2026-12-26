-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..2' as plan;
select set_config('test.'||k,gen_random_uuid()::text,true) from unnest(array['a','b','c','d','e']) k;
insert into auth.users(id,email) select current_setting('test.'||k)::uuid,'candidate-'||k||'@example.invalid' from unnest(array['a','b','c','d']) k;
-- a owns the expense with b. c is a friend of both, d only of b.
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
select least(x,y),greatest(x,y),x,now() from (values
  (current_setting('test.a')::uuid,current_setting('test.b')::uuid),(current_setting('test.a')::uuid,current_setting('test.c')::uuid),
  (current_setting('test.b')::uuid,current_setting('test.c')::uuid),(current_setting('test.b')::uuid,current_setting('test.d')::uuid)) v(x,y);

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.save_expense(jsonb_build_object('id',current_setting('test.e'),'amount_minor',600,'currency','PLN','category','dining','title','Dinner',
 'spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
 jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',300),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',300))));

select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
do $$ begin
 assert (select array_agg(user_id) from public.list_expense_candidates(current_setting('test.e')::uuid))=array[current_setting('test.c')::uuid],
  'Offered someone other than the mutual friend';
end $$;
select 'ok 1 - only friends of both can be suggested' as result;

select set_config('request.jwt.claim.sub',current_setting('test.d'),true);
do $$ begin
 assert not exists(select 1 from public.list_expense_candidates(current_setting('test.e')::uuid)),'Someone outside the expense learned who its owner knows';
end $$;
reset role;
select 'ok 2 - people outside the expense get nothing' as result;
rollback;
