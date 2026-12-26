-- TAP-compatible, rollback-only. Refunded expenses leave history but drop out of
-- balances; repayments stay so a settled share flips who owes whom.
begin;
set local plpgsql.check_asserts=on;
select '1..5' as plan;
select set_config('test.a',gen_random_uuid()::text,true),
       set_config('test.b',gen_random_uuid()::text,true),
       set_config('test.e',gen_random_uuid()::text,true),
       set_config('test.r',gen_random_uuid()::text,true),
       set_config('test.p',gen_random_uuid()::text,true),
       set_config('test.s',gen_random_uuid()::text,true),
       set_config('test.partial',gen_random_uuid()::text,true),
       set_config('test.rp',gen_random_uuid()::text,true),
       set_config('test.other',gen_random_uuid()::text,true);
insert into auth.users(id,email) values
  (current_setting('test.a')::uuid,'refund-a@example.invalid'),
  (current_setting('test.b')::uuid,'refund-b@example.invalid');
insert into public.user_connection(user_a,user_b,created_by,accepted_at)
 values(least(current_setting('test.a')::uuid,current_setting('test.b')::uuid),
        greatest(current_setting('test.a')::uuid,current_setting('test.b')::uuid),
        current_setting('test.a')::uuid,now());

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.save_expense(jsonb_build_object(
  'id',current_setting('test.e'),'amount_minor',10000,'currency','PLN','category','dining',
  'title','Refund dinner','spent_at',current_date,'paid_by',current_setting('test.a'),
  'shares',jsonb_build_array(
    jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',5000),
    jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',5000)
  )));
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.respond_to_expense_share(current_setting('test.e')::uuid,'accept');

select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin
  assert (select amount_minor from public.balance_snapshot() where person_id=current_setting('test.b')::uuid)=5000,
    'Accepted split should create a 50 balance';
end $$;

-- B settles in full, then A marks a refund → A owes B their share back.
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.create_repayment(
  current_setting('test.a')::uuid,5000,'PLN',null,current_date,current_setting('test.r')::uuid);
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin assert not exists(select 1 from public.balance_snapshot()),'Settled balance should be empty'; end $$;

select public.mark_expense_refunded(
  current_setting('test.e')::uuid,true,(select version from public.expense where id=current_setting('test.e')::uuid));
do $$ begin
  assert (select refunded_at is not null from public.expense where id=current_setting('test.e')::uuid),'refunded_at missing';
  assert (select amount_minor from public.balance_snapshot() where person_id=current_setting('test.b')::uuid)=-5000,
    'After refund + prior settlement, buyer should owe the friend their share';
  assert (select is_refunded and kind='purchase' from public.balance_history(current_setting('test.b')::uuid)
          where id=current_setting('test.e')::uuid),
    'Balance history should flag the purchase as refunded';
  assert exists(select 1 from public.activity_event where expense_id=current_setting('test.e')::uuid and kind='refunded'),
    'Refund should write activity';
end $$;
select 'ok 1 - settled refund flips the balance so the buyer can pay the share back' as result;

-- Edits and proposals are blocked while refunded; undo restores the settled empty balance.
do $$
declare
  v_blocked boolean := false;
  v_version bigint;
begin
  select version into v_version from public.expense where id=current_setting('test.e')::uuid;
  begin
    perform public.save_expense(jsonb_build_object(
      'id',current_setting('test.e'),'amount_minor',10000,'currency','PLN','category','dining',
      'title','Edited','spent_at',current_date,'paid_by',current_setting('test.a'),
      'shares',jsonb_build_array(
        jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',5000),
        jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',5000)
      )), v_version);
  exception when raise_exception then
    if sqlerrm like '%refunded%' then v_blocked := true; else raise; end if;
  end;
  assert v_blocked, 'Edited a refunded expense';
end $$;

select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
do $$
declare
  v_blocked boolean := false;
  v_version bigint;
begin
  select version into v_version from public.expense where id=current_setting('test.e')::uuid;
  begin
    perform public.create_expense_edit_proposal(current_setting('test.e')::uuid,v_version,jsonb_build_object(
      'amount_minor',10000,'category','dining','title','Proposed','spent_at',current_date,
      'paid_by',current_setting('test.a'),
      'shares',jsonb_build_array(
        jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',5000),
        jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',5000)
      )));
  exception when raise_exception then
    if sqlerrm like '%refunded%' then v_blocked := true; else raise; end if;
  end;
  assert v_blocked, 'Proposed edits on a refunded expense';
end $$;

select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
select public.mark_expense_refunded(
  current_setting('test.e')::uuid,false,(select version from public.expense where id=current_setting('test.e')::uuid));
do $$ begin
  assert (select refunded_at is null from public.expense where id=current_setting('test.e')::uuid),'refund not cleared';
  assert not exists(select 1 from public.balance_snapshot()),'Undoing refund after settle should leave balance empty';
  assert exists(select 1 from public.activity_event where expense_id=current_setting('test.e')::uuid and kind='refund_undone'),
    'Undo should write activity';
end $$;
select 'ok 2 - refunded expenses cannot be edited or proposed; undoing restores balances' as result;

-- Open (unsettled) refund clears the debt; pending shares leave awaiting.
select public.save_expense(jsonb_build_object(
  'id',current_setting('test.p'),'amount_minor',4000,'currency','PLN','category','groceries',
  'title','Pending refund','spent_at',current_date,'paid_by',current_setting('test.a'),
  'shares',jsonb_build_array(
    jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',2000),
    jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',2000)
  )));
do $$ begin
  assert (select amount_minor from public.awaiting_acceptance_snapshot() where person_id=current_setting('test.b')::uuid)=2000,
    'Pending share should await acceptance';
end $$;
select public.mark_expense_refunded(
  current_setting('test.p')::uuid,true,(select version from public.expense where id=current_setting('test.p')::uuid));
do $$ begin
  assert not exists(select 1 from public.awaiting_acceptance_snapshot()),'Refunded pending share still awaiting';
end $$;

select public.save_expense(jsonb_build_object(
  'id',current_setting('test.s'),'amount_minor',4000,'currency','PLN','category','groceries',
  'title','Open refund','spent_at',current_date,'paid_by',current_setting('test.a'),
  'shares',jsonb_build_array(
    jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',2000),
    jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',2000)
  )));
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.respond_to_expense_share(current_setting('test.s')::uuid,'accept');
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin
  assert (select amount_minor from public.balance_snapshot() where person_id=current_setting('test.b')::uuid)=2000,
    'Accepted split should be owed';
end $$;
select public.mark_expense_refunded(
  current_setting('test.s')::uuid,true,(select version from public.expense where id=current_setting('test.s')::uuid));
do $$ begin
  assert not exists(select 1 from public.balance_snapshot()),'Refunded open split still in balance';
end $$;
select 'ok 3 - open and pending refunds clear obligations and awaiting' as result;

-- Partial settle then refund: 5000 share, 2000 repaid → after refund buyer owes 2000.
select public.save_expense(jsonb_build_object(
  'id',current_setting('test.partial'),'amount_minor',10000,'currency','PLN','category','dining',
  'title','Partial','spent_at',current_date,'paid_by',current_setting('test.a'),
  'shares',jsonb_build_array(
    jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',5000),
    jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',5000)
  )));
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.respond_to_expense_share(current_setting('test.partial')::uuid,'accept');
select public.create_repayment(
  current_setting('test.a')::uuid,2000,'PLN',null,current_date,current_setting('test.rp')::uuid);
select set_config('request.jwt.claim.sub',current_setting('test.a'),true);
do $$ begin
  assert (select amount_minor from public.balance_snapshot() where person_id=current_setting('test.b')::uuid)=3000,
    'Partial repayment should leave 30 owed to A';
end $$;
select public.mark_expense_refunded(
  current_setting('test.partial')::uuid,true,(select version from public.expense where id=current_setting('test.partial')::uuid));
do $$ begin
  assert (select amount_minor from public.balance_snapshot() where person_id=current_setting('test.b')::uuid)=-2000,
    'Partial settle then refund should leave A owing the 20 already repaid';
end $$;
select 'ok 4 - partial settle then refund leaves the buyer owing what was repaid' as result;

-- Payer who is not the creator can mark a refund.
select public.save_expense(jsonb_build_object(
  'id',current_setting('test.other'),'amount_minor',6000,'currency','PLN','category','transport',
  'title','B paid','spent_at',current_date,'paid_by',current_setting('test.b'),
  'shares',jsonb_build_array(
    jsonb_build_object('user_id',current_setting('test.a'),'amount_minor',3000),
    jsonb_build_object('user_id',current_setting('test.b'),'amount_minor',3000)
  )));
select set_config('request.jwt.claim.sub',current_setting('test.b'),true);
select public.respond_to_expense_share(current_setting('test.other')::uuid,'accept');
select public.mark_expense_refunded(
  current_setting('test.other')::uuid,true,(select version from public.expense where id=current_setting('test.other')::uuid));
do $$ begin
  assert (select refunded_at is not null from public.expense where id=current_setting('test.other')::uuid),
    'Payer who is not the creator should be able to mark a refund';
end $$;
select 'ok 5 - payer who did not create the expense can mark a refund' as result;

rollback;
