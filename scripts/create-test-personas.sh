#!/bin/bash
# One-time provisioning: creates the Julia/Philip test-account users in the
# staging Supabase project and writes their real credentials into the
# gitignored Loam/Config/Secrets.xcconfig.
#
# Run this yourself in a terminal — never paste a service_role key into chat
# or commit it anywhere. Get the key from:
#   Supabase Dashboard -> loam-demo project -> Settings -> API -> service_role
#
# Usage:
#   SUPABASE_SERVICE_ROLE_KEY=... scripts/create-test-personas.sh

set -euo pipefail

SUPABASE_URL="https://iazyvupjvtuiezugurvo.supabase.co"
SECRETS_FILE="Loam/Config/Secrets.xcconfig"

if [ -z "${SUPABASE_SERVICE_ROLE_KEY:-}" ]; then
  echo "Set SUPABASE_SERVICE_ROLE_KEY (Dashboard -> loam-demo -> Settings -> API -> service_role) and re-run." >&2
  exit 1
fi

command -v jq >/dev/null || { echo "Missing jq (brew install jq)" >&2; exit 1; }

random_password() {
  # 24 chars, alnum + a couple of symbols, no shell-hostile characters.
  # Not a pipe: head closing it kills tr, which pipefail would report as a failure.
  head -c 24 < <(LC_ALL=C tr -dc 'A-Za-z0-9_-' < /dev/urandom)
}

# Prints the new user's id, or the server's response and a failure.
create_user() {
  local email="$1"
  local password="$2"
  local response status body
  response="$(curl -sS -w '\n%{http_code}' -X POST "$SUPABASE_URL/auth/v1/admin/users" \
    -H "apikey: $SUPABASE_SERVICE_ROLE_KEY" \
    -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY" \
    -H "Content-Type: application/json" \
    -d "{\"email\":\"$email\",\"password\":\"$password\",\"email_confirm\":true}")"
  status="${response##*$'\n'}"
  body="${response%$'\n'*}"
  if [[ $status != 2* ]] || ! jq -er '.id' <<< "$body"; then
    echo "Couldn't create $email (HTTP $status): $body" >&2
    return 1
  fi
}

JULIA_EMAIL="julia.test@dev.loam.app"
PHILIP_EMAIL="philip.test@dev.loam.app"
JULIA_PASSWORD=$(random_password)
PHILIP_PASSWORD=$(random_password)

# A failure stops the script here, before it touches the secrets file.
echo "Creating Julia..." >&2
JULIA_ID="$(create_user "$JULIA_EMAIL" "$JULIA_PASSWORD")"

echo "Creating Philip..." >&2
PHILIP_ID="$(create_user "$PHILIP_EMAIL" "$PHILIP_PASSWORD")"

# The file also holds the RevenueCat Test Store key; keep it across rewrites.
REVENUECAT_LINE="$(grep '^REVENUECAT_API_KEY' "$SECRETS_FILE" 2>/dev/null || true)"

cat > "$SECRETS_FILE" <<EOF
// Development-only test personas. This file is gitignored and included only by
// Debug.xcconfig. Never copy these values into a production project or scheme.
LOAM_TEST_JULIA_USER_ID = $JULIA_ID
LOAM_TEST_JULIA_EMAIL = $JULIA_EMAIL
LOAM_TEST_JULIA_PASSWORD = $JULIA_PASSWORD
LOAM_TEST_PHILIP_USER_ID = $PHILIP_ID
LOAM_TEST_PHILIP_EMAIL = $PHILIP_EMAIL
LOAM_TEST_PHILIP_PASSWORD = $PHILIP_PASSWORD
EOF
if [ -n "$REVENUECAT_LINE" ]; then printf '%s\n' "$REVENUECAT_LINE" >> "$SECRETS_FILE"; fi

echo "Wrote $SECRETS_FILE"
echo "Julia user id:  $JULIA_ID"
echo "Philip user id: $PHILIP_ID"
echo
echo "Clean-build the app so Xcode picks up the new xcconfig values."
