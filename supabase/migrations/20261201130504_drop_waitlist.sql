-- Loam no longer runs a website waitlist, so the signup table and its RPC go away.
drop function if exists public.join_waitlist(text, text);
drop table if exists private.waitlist_signup;
