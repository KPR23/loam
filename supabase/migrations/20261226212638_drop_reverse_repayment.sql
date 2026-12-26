-- No app screen ever offered undoing a repayment. reversed_at and the activity
-- trigger stay, because already reversed repayments may exist.
drop function if exists public.reverse_repayment(uuid, uuid);

notify pgrst,'reload schema';
