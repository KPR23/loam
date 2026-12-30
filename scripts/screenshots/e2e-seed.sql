-- The two accounts of the end-to-end flow, connected and with nothing shared yet.
\set ON_ERROR_STOP on

insert into public.profile (id, display_name) values
  ('00000000-0000-4000-8000-0000000000c1', 'Julia'),
  ('00000000-0000-4000-8000-0000000000c2', 'Philip')
on conflict (id) do update set display_name = excluded.display_name;

insert into public.user_connection (user_a, user_b, created_by, accepted_at)
values ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-0000000000c2',
        '00000000-0000-4000-8000-0000000000c1', now());
