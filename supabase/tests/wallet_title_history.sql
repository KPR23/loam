-- TAP-compatible, rollback-only integration test.
begin;
set local plpgsql.check_asserts=on;
select '1..4' as plan;
select set_config('test.owner',gen_random_uuid()::text,true),
  set_config('test.other',gen_random_uuid()::text,true),
  set_config('test.expense',gen_random_uuid()::text,true),
  set_config('test.fallback_expense',gen_random_uuid()::text,true);
insert into auth.users(id,email) values
  (current_setting('test.owner')::uuid,'wallet-owner@example.invalid'),
  (current_setting('test.other')::uuid,'wallet-other@example.invalid');

create function pg_temp.expense_payload(expense_id uuid,title text,note text default null)
returns jsonb language sql as $$
  select jsonb_build_object(
    'id',expense_id,'amount_minor',800,'currency','PLN','category','transport',
    'spent_at',current_date,'paid_by',auth.uid(),'title',title,'note',note,
    'shares',jsonb_build_array(jsonb_build_object('user_id',auth.uid(),'amount_minor',800))
  )
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
select public.save_expense(pg_temp.expense_payload(current_setting('test.expense')::uuid,'Orlen xyz234'));
do $$ begin
  assert not public.correct_wallet_title(current_setting('test.expense')::uuid,auth.uid(),'Wrong title','Orlen');
  assert public.correct_wallet_title(current_setting('test.expense')::uuid,auth.uid(),'Orlen xyz234','Orlen',true);
  assert (select title='Orlen' and version=2 and amount_minor=800 and title_corrected_by_ai
    from public.expense where id=current_setting('test.expense')::uuid);
  assert not public.correct_wallet_title(current_setting('test.expense')::uuid,auth.uid(),'Orlen','ORLEN');
end $$;
select 'ok 1 - rename uses the initial version and title and changes only the title' as result;

do $$ begin
  assert (select count(*)=1 from public.expense_activity(current_setting('test.expense')::uuid)
    where kind='wallet_title_corrected' and previous_expense_title='Orlen xyz234' and expense_title='Orlen'
      and used_apple_intelligence);
  assert not exists(select 1 from public.activity_inbox() where expense_id=current_setting('test.expense')::uuid);
end $$;
select 'ok 2 - both titles appear in history once without an unread item' as result;

do $$ declare e uuid:=current_setting('test.expense')::uuid; f uuid:=current_setting('test.fallback_expense')::uuid;
begin
  perform public.save_expense(pg_temp.expense_payload(e,'Orlen','A note'),2);
  assert (select title_corrected_by_ai from public.expense where id=e);
  perform public.save_expense(pg_temp.expense_payload(e,'Fuel'),3);
  assert not (select title_corrected_by_ai from public.expense where id=e);
  assert (select used_apple_intelligence from public.expense_activity(e) where kind='wallet_title_corrected');
  perform public.save_expense(pg_temp.expense_payload(f,'Orlen xyz234'));
  assert public.correct_wallet_title(f,auth.uid(),'Orlen xyz234','Orlen');
  assert not (select title_corrected_by_ai from public.expense where id=f);
  assert not (select used_apple_intelligence from public.expense_activity(f) where kind='wallet_title_corrected');
end $$;
select 'ok 3 - the badge follows the current AI title and historical attribution survives a manual rename' as result;

-- An expense the owner could still correct, so only the caller check can refuse anyone else.
select set_config('test.guarded',gen_random_uuid()::text,true);
select public.save_expense(pg_temp.expense_payload(current_setting('test.guarded')::uuid,'Shell xyz')
  ||jsonb_build_object('merchant','Shell xyz'));
select set_config('request.jwt.claim.sub',current_setting('test.other'),true);
do $$ declare g uuid:=current_setting('test.guarded')::uuid; o uuid:=current_setting('test.owner')::uuid; begin
  assert not public.correct_wallet_title(g,o,'Shell xyz','Shell');
  assert not public.correct_wallet_title(g,auth.uid(),'Shell xyz','Shell');
  assert not public.correct_wallet_merchant(g,o,'Shell xyz','Shell',true);
  assert not public.correct_wallet_merchant(g,auth.uid(),'Shell xyz','Shell',true);
  assert not public.correct_wallet_category(g,o,'transport','dining',true);
  assert not public.correct_wallet_category(g,auth.uid(),'transport','dining',true);
  assert not exists(select 1 from public.expense_activity(current_setting('test.expense')::uuid));
end $$;
select set_config('request.jwt.claim.sub',current_setting('test.owner'),true);
do $$ declare g uuid:=current_setting('test.guarded')::uuid; begin
  assert public.correct_wallet_title(g,auth.uid(),'Shell xyz','Shell'),'The owner could not correct the title';
  assert public.correct_wallet_merchant(g,auth.uid(),'Shell xyz','Shell',true),'The owner could not correct the merchant';
  assert public.correct_wallet_category(g,auth.uid(),'transport','dining',true),'The owner could not correct the category';
end $$;
select set_config('request.jwt.claim.sub',current_setting('test.other'),true);
do $$ declare g uuid:=current_setting('test.guarded')::uuid; begin
  assert not public.revert_wallet_correction(g,'merchant');
  assert not public.revert_wallet_correction(g,'category');
end $$;
select 'ok 4 - correction and history are restricted to the owner' as result;
rollback;
