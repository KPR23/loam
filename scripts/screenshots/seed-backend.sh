#!/bin/bash
# Creates the two sample users on a running local Supabase stack and loads seed.sql, then one account per
# named scenario in scenarios.tsv (<name>@screenshots.invalid, password screenshot-<name>) filled by scenarios.sql.
# Everything here is fake and local; the credentials are the ones the screenshot workflow passes to the app.
#
# Usage: scripts/screenshots/seed-backend.sh   (after `supabase start`)

set -euo pipefail

cd "$(dirname "$0")/../.."

eval "$(supabase status -o env | grep -E '^(API_URL|SERVICE_ROLE_KEY|DB_URL)=')"

create_user() {
  curl --fail --silent --show-error --output /dev/null --request POST "$API_URL/auth/v1/admin/users" \
    --header "apikey: $SERVICE_ROLE_KEY" --header "Authorization: Bearer $SERVICE_ROLE_KEY" \
    --header 'Content-Type: application/json' \
    --data "{\"id\":\"$1\",\"email\":\"$2\",\"password\":\"$3\",\"email_confirm\":true,\"user_metadata\":{\"full_name\":\"$4\"}}"
}

create_user 00000000-0000-4000-8000-0000000000a1 julia@screenshots.invalid screenshot-julia Julia
create_user 00000000-0000-4000-8000-0000000000b2 philip@screenshots.invalid screenshot-philip Philip

psql "$DB_URL" --quiet --file scripts/screenshots/seed.sql
echo "Seeded Julia and Philip."

# The end-to-end flow (LoamUITests/EndToEndTests) gets a pair of its own: friends with nothing between them.
create_user 00000000-0000-4000-8000-0000000000c1 e2e-julia@screenshots.invalid e2e-julia Julia
create_user 00000000-0000-4000-8000-0000000000c2 e2e-philip@screenshots.invalid e2e-philip Philip
psql "$DB_URL" --quiet --file scripts/screenshots/e2e-seed.sql

while IFS=$'\t' read -r name id _; do
  case "$name" in ''|'#'*) continue ;; esac
  create_user "$id" "$name@screenshots.invalid" "screenshot-$name" Julia
  psql "$DB_URL" --quiet --single-transaction -v scenario="$name" -v subject="$id" -v partner=00000000-0000-4000-8000-0000000000b2 \
    --file scripts/screenshots/scenarios.sql < /dev/null
done < scripts/screenshots/scenarios.tsv
echo "Seeded scenarios: $(grep -v '^#' scripts/screenshots/scenarios.tsv | cut -f1 | tr '\n' ' ')"
