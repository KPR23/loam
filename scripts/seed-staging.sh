#!/bin/bash
# Puts one named scenario (scripts/screenshots/scenarios.tsv) on the Julia test account in the staging
# Supabase project (loam-demo), which Loam Dev and Loam RC share. Sign in as Julia in Loam Dev afterwards
# (Profile → Developer, or the sign-in screen's test account button) to see it.
#
# It first deletes the expenses that only Julia, Philip and Julia's friends without an account take part in
# (created by Julia or by Philip) and Julia's and Philip's repayments with friends without an account, then
# loads the scenario. Expenses shared with anyone else, such as your own account, are never touched.
# Without --yes it only prints what it would delete.
# Friends stay: Julia keeps Philip and her friends without an account (scenarios reuse those by name), so
# `empty` here means no expenses rather than a brand-new account.
#
# Usage: SUPABASE_DB_URL=... scripts/seed-staging.sh [--yes] <scenario>
#   SUPABASE_DB_URL is loam-demo's connection string (Dashboard → loam-demo → Connect → Session pooler);
#   keep it out of the repo. Julia's and Philip's IDs come from Loam/Config/Secrets.xcconfig.
#   Scenarios: scripts/screenshots/capture.sh --list

set -euo pipefail
cd "$(dirname "$0")/.."

STAGING_REF=iazyvupjvtuiezugurvo
SECRETS=Loam/Config/Secrets.xcconfig
APPLY=false
SCENARIO=""
while [ $# -gt 0 ]; do
  case "$1" in
    --yes) APPLY=true; shift ;;
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "Unknown option $1" >&2; exit 2 ;;
    *) SCENARIO="$1"; shift ;;
  esac
done
[ -n "$SCENARIO" ] || { echo "Usage: $0 [--yes] <scenario>" >&2; exit 2; }
[[ $SCENARIO =~ ^[a-z0-9-]+$ ]] && SCENARIO="$SCENARIO" awk -F'\t' \
  '!/^#/ && NF >= 2 && $1 == ENVIRON["SCENARIO"] { found = 1 } END { exit !found }' scripts/screenshots/scenarios.tsv || { echo "Unknown scenario '$SCENARIO' (scripts/screenshots/capture.sh --list)" >&2; exit 2; }
[ -n "${SUPABASE_DB_URL:-}" ] || { echo "Set SUPABASE_DB_URL to loam-demo's connection string" >&2; exit 2; }
# Never production: the connection string must point at the staging project itself, either its direct host
# db.<ref>.supabase.co or a Supabase pooler host with the user postgres.<ref>. Query parameters other than
# sslmode could redirect the connection, so they are refused; the password is ignored.
refuse_url() { echo "SUPABASE_DB_URL: $1; refusing" >&2; exit 2; }
[[ $SUPABASE_DB_URL == postgres://* || $SUPABASE_DB_URL == postgresql://* ]] \
  || refuse_url "not a postgresql://user:password@host/... URL"
url_rest="${SUPABASE_DB_URL#*://}"
url_authority="${url_rest%%[/?#]*}"
url_tail="${url_rest:${#url_authority}}"
if [[ $url_tail == *\?* ]]; then
  url_query="${url_tail#*\?}"; url_query="${url_query%%#*}"
  IFS='&' read -ra url_params <<< "$url_query"
  for param in "${url_params[@]}"; do
    [[ -z $param || $param == sslmode=* ]] || refuse_url "only sslmode may follow '?'"
  done
fi
[[ $url_authority == *@* ]] || refuse_url "no user"
url_user="${url_authority%@*}"; url_user="${url_user%%:*}"
url_host="${url_authority##*@}"; url_host="${url_host%:*}"
[[ $url_host =~ ^[a-z0-9.-]+$ ]] || refuse_url "unexpected host '$url_host'"
[[ $url_host == "db.$STAGING_REF.supabase.co" ]] \
  || [[ $url_user == "postgres.$STAGING_REF" && $url_host == *.pooler.supabase.com ]] \
  || refuse_url "not loam-demo ($STAGING_REF)"
unset PGHOSTADDR PGSERVICE PGSERVICEFILE  # Would otherwise fill in where the URL is silent.
command -v psql >/dev/null || { echo "Missing psql" >&2; exit 1; }

[ -f "$SECRETS" ] || { echo "No $SECRETS; run scripts/create-test-personas.sh first" >&2; exit 1; }
value() { sed -n "s/^$1[[:space:]]*=[[:space:]]*//p" "$SECRETS" | tail -1 | tr -d '[:space:]' || true; }
JULIA="$(value LOAM_TEST_JULIA_USER_ID)"
PHILIP="$(value LOAM_TEST_PHILIP_USER_ID)"
uuid='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
[[ $JULIA =~ $uuid && $PHILIP =~ $uuid ]] || { echo "No Julia/Philip user IDs in $SECRETS (scripts/create-test-personas.sh)" >&2; exit 1; }

# Expenses whose every participant is Julia, Philip or a friend without an account of either, by creator.
SELECT_SQL="
with allowed(id) as (
  select :'julia'::uuid union select :'philip'::uuid
  union select p.id from public.profile p where p.managed_by in (:'julia'::uuid, :'philip'::uuid)
)
select e.id, e.created_by from public.expense e
where e.created_by in (:'julia'::uuid, :'philip'::uuid)
  and exists (select 1 from public.expense_share s where s.expense_id = e.id and s.user_id = :'julia'::uuid)
  and not exists (select 1 from public.expense_share s where s.expense_id = e.id and s.user_id not in (select id from allowed))"

PSQL=(psql "$SUPABASE_DB_URL" --quiet --no-psqlrc -v ON_ERROR_STOP=1 -v julia="$JULIA" -v philip="$PHILIP")

echo "== Julia's test data in loam-demo that would be replaced =="
"${PSQL[@]}" --tuples-only <<SQL
select count(*) filter (where created_by = :'julia'::uuid) || ' created by Julia, '
    || count(*) filter (where created_by = :'philip'::uuid) || ' created by Philip'
from ($SELECT_SQL) x;
SQL

if ! $APPLY; then
  echo "Dry run. Add --yes to delete those and load '$SCENARIO'."
  exit 0
fi

echo "== Deleting them and loading '$SCENARIO' =="
# One transaction: if the load fails, the deletes roll back too. Each creator deletes their own, as the app
# does, so the usual policies and activity triggers apply; a row a policy kept back aborts the whole run.
DELETE_SQL="$(mktemp)"
trap 'rm -f "$DELETE_SQL"' EXIT
cat > "$DELETE_SQL" <<SQL
-- Two runs at once would both find nothing to replace and both load; the second one waits here instead.
select pg_advisory_xact_lock(hashtext('seed-staging:' || :'julia'));
-- Locking the rows keeps anyone from adding a share to one of them (a new share's foreign key needs the
-- row) between choosing it and deleting it.
select set_config('seed.julia_ids', coalesce(string_agg(id::text, ','), ''), true) from ($SELECT_SQL for update of e) x where created_by = :'julia'::uuid;
select set_config('seed.philip_ids', coalesce(string_agg(id::text, ','), ''), true) from ($SELECT_SQL for update of e) x where created_by = :'philip'::uuid;
-- An edit that held a row when it was locked may have added a share the locking statement's snapshot
-- didn't see. Now that the rows are held, a new statement checks them again and keeps only eligible ones.
select set_config('seed.julia_ids', coalesce(string_agg(id::text, ','), ''), true) from ($SELECT_SQL) x
where id = any(string_to_array(nullif(current_setting('seed.julia_ids'), ''), ',')::uuid[]);
select set_config('seed.philip_ids', coalesce(string_agg(id::text, ','), ''), true) from ($SELECT_SQL) x
where id = any(string_to_array(nullif(current_setting('seed.philip_ids'), ''), ',')::uuid[]);
set local role authenticated;
select set_config('request.jwt.claim.sub', :'julia', true);
delete from public.expense where id = any(string_to_array(nullif(current_setting('seed.julia_ids'), ''), ',')::uuid[]);
select set_config('request.jwt.claim.sub', :'philip', true);
delete from public.expense where id = any(string_to_array(nullif(current_setting('seed.philip_ids'), ''), ',')::uuid[]);
reset role;
-- Repayments with a friend without an account belong to the expenses above; left behind, they would count
-- against the scenario's new ones. No participant can delete a repayment, so this runs as the owner.
delete from public.repayment r using public.profile p
where p.managed_by in (:'julia'::uuid, :'philip'::uuid)
  and ((r.from_user = p.id and r.to_user in (:'julia'::uuid, :'philip'::uuid))
    or (r.to_user = p.id and r.from_user in (:'julia'::uuid, :'philip'::uuid)));
do \$\$ begin
  if exists (select 1 from public.expense e
             where e.id = any(string_to_array(nullif(current_setting('seed.julia_ids'), ''), ',')::uuid[])
                or e.id = any(string_to_array(nullif(current_setting('seed.philip_ids'), ''), ',')::uuid[])) then
    raise exception 'Some expenses were not deleted; nothing changed';
  end if;
end \$\$;
SQL
"${PSQL[@]}" --single-transaction -v scenario="$SCENARIO" -v subject="$JULIA" -v partner="$PHILIP" \
  --file "$DELETE_SQL" --file scripts/screenshots/scenarios.sql < /dev/null
echo "Done. Sign in as Julia in Loam Dev to see '$SCENARIO'."
