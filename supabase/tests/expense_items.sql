-- TAP-compatible, rollback-only integration tests. Use supabase test db.
begin;
set local plpgsql.check_asserts=on;
select '1..6' as plan;
select set_config('test.a',gen_random_uuid()::text,true),set_config('test.b',gen_random_uuid()::text,true),
 set_config('test.c',gen_random_uuid()::text,true),set_config('test.e',gen_random_uuid()::text,true);
insert into auth.users(id,email) values(current_setting('test.a')::uuid,'items-a@example.invalid'),
 (current_setting('test.b')::uuid,'items-b@example.invalid'),(current_setting('test.c')::uuid,'items-c@example.invalid');
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
 values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),current_setting('test.a')::uuid,now());
-- A paid 1000, split with B: a 400 item for B alone and a 600 remainder shared. Callers override fields.
create function pg_temp.expense(p_changes jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('id',current_setting('test.e'),'amount_minor',1000,'currency','PLN','category','groceries',
    'spent_at',current_date,'paid_by',current_setting('test.a'),'shares',jsonb_build_array(
    jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',300),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',700)),
    'items',jsonb_build_array(jsonb_build_object('name','Beer','amount_minor',400,'assignee_ids',jsonb_build_array(current_setting('test.b')),'source','scan','quantity',2),
      jsonb_build_object('name','Chips','amount_minor',200)))||p_changes
$$;
create function pg_temp.version() returns bigint language sql as $$
  select version from public.expense where id=current_setting('test.e')::uuid
$$;
create function pg_temp.item_count() returns bigint language sql as $$
  select count(*) from public.expense_item where expense_id=current_setting('test.e')::uuid
$$;
create function pg_temp.fails(p_sql text) returns boolean language plpgsql as $$
begin execute p_sql; return false; exception when others then return true; end $$;

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.save_expense(pg_temp.expense());
do $$ begin
 assert pg_temp.item_count()=2,'Items not saved';
 assert (select array_agg(name order by position)=array['Beer','Chips'] from public.expense_item where expense_id=current_setting('test.e')::uuid),'Items out of order';
 assert (select assignee_ids=array[current_setting('test.b')::uuid] and source='scan' and quantity=2 from public.expense_item where name='Beer'),'Beer lost its details';
 assert (select assignee_ids is null and source='manual' and quantity is null from public.expense_item where name='Chips'),'Chips gained details';
end $$;
select 'ok 1 - items are saved in order with their assignees, source and quantity' as result;

-- B reads the items, and a stranger doesn't.
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
do $$ begin assert pg_temp.item_count()=2,'A participant can''t read the items'; end $$;
select set_config('request.jwt.claim.sub',current_setting('test.c'),true);
do $$ begin
 assert pg_temp.item_count()=0,'A stranger reads the items';
 assert pg_temp.fails('insert into public.expense_item(expense_id,position,name,amount_minor) values(current_setting(''test.e'')::uuid,9,''x'',1)'),'A client wrote an item directly';
end $$;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select 'ok 2 - items are readable by participants only and writable only through the RPC' as result;

-- A payload without the key keeps the items; an amount or share change from an older app drops them.
select public.save_expense(pg_temp.expense('{"title":"Shop"}')-'items',pg_temp.version());
do $$ begin assert pg_temp.item_count()=2,'An older client cleared the items'; end $$;
select public.save_expense(pg_temp.expense(jsonb_build_object('amount_minor',1200,'shares',jsonb_build_array(
 jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',600),jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',600))))-'items',pg_temp.version());
do $$ begin assert pg_temp.item_count()=0,'Stale items survived a change from an older client'; end $$;
select 'ok 3 - an older client keeps the items unless it changes what they were split into' as result;

-- An empty array clears them; a new list replaces them.
select public.save_expense(pg_temp.expense(),pg_temp.version());
select public.save_expense(pg_temp.expense('{"items":[]}'),pg_temp.version());
do $$ begin assert pg_temp.item_count()=0,'An empty list kept the items'; end $$;
select public.save_expense(pg_temp.expense(),pg_temp.version());
select public.save_expense(pg_temp.expense(jsonb_build_object('items',jsonb_build_array(jsonb_build_object('name','  Milk ','amount_minor',100)))),pg_temp.version());
do $$ begin assert (select count(*)=1 and min(name)='Milk' and min(position)=0 from public.expense_item where expense_id=current_setting('test.e')::uuid),'Items not replaced'; end $$;
select 'ok 4 - the items sent replace the current ones' as result;

do $$ begin
 assert pg_temp.fails($q$select public.save_expense(pg_temp.expense(jsonb_build_object('items',jsonb_build_array(
   jsonb_build_object('name','Big','amount_minor',900),jsonb_build_object('name','Bigger','amount_minor',101)))),pg_temp.version())$q$),'Items above the total were accepted';
 assert pg_temp.fails($q$select public.save_expense(pg_temp.expense(jsonb_build_object('items',jsonb_build_array(
   jsonb_build_object('name','Gift','amount_minor',100,'assignee_ids',jsonb_build_array(current_setting('test.c')))))),pg_temp.version())$q$),'A stranger was assigned an item';
 assert pg_temp.fails($q$select public.save_expense(pg_temp.expense(jsonb_build_object('items',jsonb_build_array(jsonb_build_object('name',' ','amount_minor',100)))),pg_temp.version())$q$),'A blank name was accepted';
 assert pg_temp.fails($q$select public.save_expense(pg_temp.expense(jsonb_build_object('items',jsonb_build_array(jsonb_build_object('amount_minor',100)))),pg_temp.version())$q$),'A missing name was accepted';
 assert pg_temp.fails($q$select public.save_expense(pg_temp.expense(jsonb_build_object('items',jsonb_build_array(jsonb_build_object('name','Neg','amount_minor',-5)))),pg_temp.version())$q$),'A negative amount was accepted';
 assert pg_temp.fails($q$select public.save_expense(pg_temp.expense(jsonb_build_object('items',jsonb_build_array(jsonb_build_object('name','Odd','amount_minor',5,'source','magic')))),pg_temp.version())$q$),'An unknown source was accepted';
 assert pg_temp.fails($q$select public.save_expense(pg_temp.expense(jsonb_build_object('items','"nope"'::jsonb)),pg_temp.version())$q$),'Items that aren''t a list were accepted';
 assert pg_temp.fails($q$select public.save_expense(pg_temp.expense(jsonb_build_object('items',jsonb_build_array(jsonb_build_object('name','Null','amount_minor',100,'assignee_ids','[null]'::jsonb)))),pg_temp.version())$q$),'A null assignee was accepted';
 assert pg_temp.item_count()=1,'A rejected save changed the items';
end $$;
select 'ok 5 - items above the total, outside the participants or malformed are rejected' as result;

-- B suggests items; they apply when A accepts, and a suggestion from an older app leaves them.
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select set_config('test.p1',public.create_expense_edit_proposal(current_setting('test.e')::uuid,pg_temp.version(),
 pg_temp.expense(jsonb_build_object('items',jsonb_build_array(jsonb_build_object('name','Tea','amount_minor',50))))-'id')::text,true);
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.respond_to_edit_proposal(current_setting('test.p1')::uuid,true);
do $$ begin assert (select array_agg(name)=array['Tea'] from public.expense_item where expense_id=current_setting('test.e')::uuid),'A suggested item list wasn''t applied'; end $$;
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select set_config('test.p2',public.create_expense_edit_proposal(current_setting('test.e')::uuid,pg_temp.version(),
 pg_temp.expense('{"title":"Weekly shop"}')-'id'-'items')::text,true);
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.respond_to_edit_proposal(current_setting('test.p2')::uuid,true);
do $$ begin
 assert (select array_agg(name)=array['Tea'] from public.expense_item where expense_id=current_setting('test.e')::uuid),'An older suggestion cleared the items';
 assert (select title='Weekly shop' from public.expense where id=current_setting('test.e')::uuid),'The suggestion wasn''t applied';
end $$;
select 'ok 6 - suggested items apply on accept and an older suggestion leaves them' as result;
rollback;
