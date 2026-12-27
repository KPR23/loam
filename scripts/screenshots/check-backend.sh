#!/usr/bin/env bash
# Asks the screenshot backend (through its tunnel) what the app will ask it: is it up, and does the sample
# user sign in. Used by the Screenshots workflow so a backend that stopped answering fails with a clear
# message instead of as "No main tabs after signing in" after the app waited on a spinner.
#
#   check-backend.sh <backend url> <anon key>            fails when nothing answers (3 tries)
#   check-backend.sh <backend url> <anon key> --report   prints the same, always exits 0
#
# The sample user comes from SAMPLE_JULIA_EMAIL, SAMPLE_JULIA_PASSWORD and SAMPLE_JULIA_ID.
set -uo pipefail

url="${1:?backend url}"
anon="${2:?anon key}"
report_only=false
[[ ${3:-} == --report ]] && report_only=true

check() {
  local health sign_in user
  health="$(curl --silent --max-time 15 --output /dev/null --write-out '%{http_code} in %{time_total}s' \
    "$url/auth/v1/health" --header "apikey: $anon")" || health="no answer (curl exit $?)"
  sign_in="$(curl --silent --max-time 20 --write-out '\n%{http_code} in %{time_total}s' \
    "$url/auth/v1/token?grant_type=password" --header "apikey: $anon" --header 'Content-Type: application/json' \
    --data "{\"email\":\"$SAMPLE_JULIA_EMAIL\",\"password\":\"$SAMPLE_JULIA_PASSWORD\"}")" || sign_in="no answer (curl exit $?)"
  user="$(printf '%s' "$sign_in" | head -1 | jq -r '.user.id // .error_description // .msg // "no user"' 2>/dev/null || echo "not JSON")"
  echo "  health: $health"
  echo "  sign-in: $(printf '%s' "$sign_in" | tail -1), user $user"
  # Remembered for the closing message: nothing answering is the tunnel, an answer that refuses the sample
  # user is the backend the pull request started, which the tunnel doesn't explain.
  [[ $health == 200* ]] && answered=true || answered=false
  [[ $health == 200* && $user == "$SAMPLE_JULIA_ID" ]]
}

answered=false
for attempt in 1 2 3; do
  echo "Backend check, attempt $attempt ($url)"
  if check; then
    echo "The backend answers and the sample user signs in."
    exit 0
  fi
  [[ $attempt == 3 ]] || sleep 5
done

if [[ $answered == true ]]; then
  echo "The backend answers through its tunnel but does not sign the sample user in, so the app could not sign in. Check the Backend job's seed and migrations for this pull request." >&2
else
  echo "The backend does not answer through its tunnel, so the app could not sign in. The tunnel or the Backend job stopped; the pull request's code did not get that far." >&2
fi
$report_only && exit 0
exit 1
