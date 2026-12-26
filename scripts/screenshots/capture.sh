#!/bin/bash
# Captures the PR screenshot flows on a local simulator, light and dark, against a local Supabase stack.
# The same flows as the Screenshots workflow (LoamUITests), without CI's wait: the app is built once into
# build/screenshots and reused, and the backend is the local stack, so no tunnel is involved.
# This loads the Mac (Docker, a build and a simulator at once). scripts/screenshots/ci.sh <pr> takes the same
# screenshots in CI instead; use this one offline or for a branch without a PR.
# To keep the Mac usable it builds at low priority on half the cores, and afterwards stops the backend and
# shuts the simulator down if it started them (--keep keeps both for a quick next run).
#
# Usage: scripts/screenshots/capture.sh [options] [screen ...]
#   scripts/screenshots/capture.sh                       # the standard set (Expenses, Add expense, Balances, Activity, Profile)
#   scripts/screenshots/capture.sh profile-bottom friends # only those screens (add `standard` to keep the standard set)
#   scripts/screenshots/capture.sh --list                 # the screens that can be named
#   scripts/screenshots/capture.sh --ipad --orientation both  # the standard set on an iPad, portrait and landscape
#
# Options:
#   --out DIR          Where the PNGs go (default build/screenshots/out). Emptied first.
#   --device NAME      Simulator device type to use (default: iPhone 17 Pro, or the first iPhone 1x that exists).
#                      An iPad name, such as "iPad Pro 13-inch (M5)", falls back to the newest large iPad that exists.
#                      SCREENSHOT_DEVICE sets it too.
#   --ipad             Same as --device "iPad Pro 13-inch (M5)".
#   --orientation O    portrait, landscape or both (default portrait). Landscape files end in -landscape, so
#                      portrait ones keep their names. Use landscape only on an iPad; iPhone Loam is portrait-only.
#   --appearance A     light, dark or both (default both).
#   --scenario NAME    Sample data to show: a name from scenarios.tsv (pending, month-up, …; --list shows
#                      them) instead of Julia's baseline. Files are named <screen>-<scenario>-light.png.
#   --reseed           Reset the local database and load the sample data again.
#   --keep             Leave the backend and simulator running for the next run (default: stop what this run started).
#   --jobs N           Parallel build jobs (default: half the CPU cores).
#
# Needs Xcode, Docker and the Supabase CLI. Screen names follow RequestedScreenshots.swift.

set -euo pipefail
cd "$(dirname "$0")/../.."

OUT="build/screenshots/out"
DEVICE="${SCREENSHOT_DEVICE:-iPhone 17 Pro}"
APPEARANCE=both
ORIENTATION="${SCREENSHOT_ORIENTATION:-portrait}"
RESEED=false
SCENARIO=""
KEEP=false
CPUS="$(sysctl -n hw.ncpu 2>/dev/null || echo 8)"; JOBS=$(( CPUS > 1 ? CPUS / 2 : 1 ))
SCREENS=()
DERIVED="build/screenshots/DerivedData"

JULIA_ID=00000000-0000-4000-8000-0000000000a1
JULIA_EMAIL=julia@screenshots.invalid
JULIA_PASSWORD=screenshot-julia
PHILIP_ID=00000000-0000-4000-8000-0000000000b2
PHILIP_EMAIL=philip@screenshots.invalid
PHILIP_PASSWORD=screenshot-philip

while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="$2"; shift 2 ;;
    --device) DEVICE="$2"; shift 2 ;;
    --ipad) DEVICE="iPad Pro 13-inch (M5)"; shift ;;
    --orientation)
      case "$2" in portrait|landscape|both) ORIENTATION="$2" ;; *) echo "--orientation takes portrait, landscape or both" >&2; exit 2 ;; esac
      shift 2 ;;
    --appearance)
      case "$2" in light|dark|both) APPEARANCE="$2" ;; *) echo "--appearance takes light, dark or both" >&2; exit 2 ;; esac
      shift 2 ;;
    --reseed) RESEED=true; shift ;;
    --scenario) SCENARIO="$(printf '%s' "$2" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9-')"; shift 2 ;;
    --keep) KEEP=true; shift ;;
    --stop-backend) shift ;; # The default now; kept so old commands still work.
    --jobs) JOBS="$2"; shift 2 ;;
    --list)
      grep -oE '^        "[a-z0-9-]+": \{' LoamUITests/RequestedScreenshots.swift | tr -d ' ":{'
      echo polish; echo standard
      echo; echo "Scenarios (--scenario):"; echo "  baseline  Julia's everyday data (default)"
      grep -v '^#' scripts/screenshots/scenarios.tsv | awk -F'\t' '{ printf "  %-20s %s\n", $1, $3 }'
      exit 0 ;;
    -h|--help) sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "Unknown option $1" >&2; exit 2 ;;
    *) SCREENS+=("$(printf '%s' "$1" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9-')"); shift ;;
  esac
done
SCREENS_CSV="$(IFS=,; echo "${SCREENS[*]-}")"
[ "$SCENARIO" = baseline ] && SCENARIO=""
SCENARIO_ID=""
if [ -n "$SCENARIO" ]; then
  SCENARIO_ID="$(awk -F'\t' -v n="$SCENARIO" '$1 == n { print $2 }' scripts/screenshots/scenarios.tsv)"
  [ -n "$SCENARIO_ID" ] || { echo "Unknown scenario '$SCENARIO' (see --list)" >&2; exit 2; }
fi
# One simulator per device type, so --device never reuses a phone of another size.
SIM_NAME="Loam Screenshots ($DEVICE)"

for tool in xcodebuild xcrun supabase docker curl jq psql; do
  command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
done

# --- Backend --------------------------------------------------------------------------------------------
STARTED_BACKEND=false
if ! supabase status >/dev/null 2>&1; then
  echo "== Starting the local backend =="
  mkdir -p supabase/.temp
  [ -f supabase/.temp/postgres-version ] || printf 17.6.1.166 > supabase/.temp/postgres-version
  supabase start -x studio,logflare,vector,imgproxy,mailpit,edge-runtime,realtime,postgres-meta
  STARTED_BACKEND=true
fi
# On any exit, failures included, stops the backend and simulator, but only ones this script started.
UDID=""
BOOTED_SIM=false
cleanup() {
  $KEEP && return
  if $BOOTED_SIM && [ -n "$UDID" ]; then xcrun simctl shutdown "$UDID" 2>/dev/null || true; fi
  if $STARTED_BACKEND; then supabase stop || true; fi  # Keeps the data volumes.
}
trap cleanup EXIT
eval "$(supabase status -o env | grep -E '^(API_URL|ANON_KEY)=')"

# The last scenario's expenses exist only once seed-backend.sh committed everything, so they stand for all of
# the sample data: signing in as that account and finding at least one expense of theirs.
LAST_SCENARIO="$(grep -v '^#' scripts/screenshots/scenarios.tsv | tail -1 | cut -f1)"
# Scenario dates are relative to the day they were loaded, so data from an earlier month would show the wrong
# months. That account has expenses this month, so a scenario run also needs one dated this month.
SEEDED_SINCE=""
[ -n "$SCENARIO" ] && SEEDED_SINCE="&spent_at=gte.$(date +%Y-%m-01)"
signed_in() {
  local token
  token="$(curl --silent --max-time 20 "$API_URL/auth/v1/token?grant_type=password" --header "apikey: $ANON_KEY" \
    --header 'Content-Type: application/json' \
    --data "{\"email\":\"$LAST_SCENARIO@screenshots.invalid\",\"password\":\"screenshot-$LAST_SCENARIO\"}" \
    | jq -er '.access_token' 2>/dev/null)" || return 1
  curl --silent --max-time 20 "$API_URL/rest/v1/expense?select=id&limit=1$SEEDED_SINCE" --header "apikey: $ANON_KEY" \
    --header "Authorization: Bearer $token" | jq -e 'type == "array" and length > 0' >/dev/null 2>&1
}
if $RESEED; then
  echo "== Resetting the database =="
  supabase db reset
fi
# Auth can take a moment after `supabase start`, so a failed check is retried before it counts.
seeded=false
for _ in 1 2 3; do signed_in && { seeded=true; break; }; sleep 3; done
if ! $seeded; then
  # Julia without (current) scenario data means data from before the scenarios or from an earlier month.
  # seed.sql can't top that up, and resetting someone's local database unasked is not this script's call.
  if ! $RESEED && curl --silent --max-time 20 "$API_URL/auth/v1/token?grant_type=password" --header "apikey: $ANON_KEY" \
      --header 'Content-Type: application/json' --data "{\"email\":\"$JULIA_EMAIL\",\"password\":\"$JULIA_PASSWORD\"}" \
      | jq -e '.user.id' >/dev/null 2>&1; then
    echo "The local database has older sample data (from before the scenarios, or loaded in an earlier month). Run again with --reseed (resets it)." >&2
    exit 1
  fi
  echo "== Loading the sample data =="
  scripts/screenshots/seed-backend.sh
fi

# --- Simulator ------------------------------------------------------------------------------------------
# One dedicated device, reused between runs so it stays booted and warm.
UDID="$(xcrun simctl list devices available -j | jq -r --arg n "$SIM_NAME" '[.devices[][] | select(.name == $n)][0].udid // empty')"
if [ -z "$UDID" ]; then
  read -r TYPE RUNTIME <<< "$(xcrun simctl list devices available -j | python3 -c "
import json, re, sys
data = json.load(sys.stdin)
want = sys.argv[1]
runtimes = sorted((r for r in data['devices'] if 'SimRuntime.iOS' in r), key=lambda r: [int(n) for n in re.findall(r'\d+', r.rsplit('.', 1)[-1])], reverse=True)
if want.startswith('iPad'):
    fallbacks = ['iPad Pro 13-inch (M5)', 'iPad Pro 13-inch (M4)', 'iPad Air 13-inch (M3)', 'iPad Air 13-inch (M2)', 'iPad Pro 11-inch (M5)', 'iPad Pro 11-inch (M4)']
else:
    fallbacks = ['iPhone 17 Pro', 'iPhone 16 Pro']
for name in [want] + fallbacks:
    for runtime in runtimes:
        for d in data['devices'][runtime]:
            if d['name'] == name:
                print(d['deviceTypeIdentifier'], runtime); sys.exit(0)
sys.exit('No suitable simulator found for ' + want)
" "$DEVICE")"
  UDID="$(xcrun simctl create "$SIM_NAME" "$TYPE" "$RUNTIME")"
fi
echo "== Simulator $UDID =="
xcrun simctl list devices -j | jq -e --arg u "$UDID" '[.devices[][] | select(.udid == $u and .state == "Shutdown")] | length > 0' >/dev/null \
  && BOOTED_SIM=true  # Only a simulator this run boots is this run's to shut down.
xcrun simctl bootstatus "$UDID" -b >/dev/null

# --- Build (incremental) --------------------------------------------------------------------------------
echo "== Building =="
# Noted before the build, so upload.sh names the commit and data that were captured, not what is checked out later.
SHA="$(git rev-parse --short=8 HEAD)"
build() {
  nice -n 15 xcodebuild build-for-testing -jobs "$JOBS" \
    -project Loam.xcodeproj -scheme Loam -configuration Debug \
    -destination "platform=iOS Simulator,id=$UDID" \
    -only-testing:LoamUITests \
    -derivedDataPath "$DERIVED" \
    -skipPackagePluginValidation COMPILER_INDEX_STORE_ENABLE=NO \
    "LOAM_TEST_JULIA_USER_ID=$JULIA_ID" "LOAM_TEST_JULIA_EMAIL=$JULIA_EMAIL" "LOAM_TEST_JULIA_PASSWORD=$JULIA_PASSWORD" \
    "LOAM_TEST_PHILIP_USER_ID=$PHILIP_ID" "LOAM_TEST_PHILIP_EMAIL=$PHILIP_EMAIL" "LOAM_TEST_PHILIP_PASSWORD=$PHILIP_PASSWORD"
}
mkdir -p build/screenshots
rm -f "$DERIVED"/Build/Products/*.xctestrun
if command -v xcpretty >/dev/null 2>&1; then build | xcpretty; else build >build/screenshots/build.log 2>&1 || { tail -40 build/screenshots/build.log; exit 1; }; fi

# --- Capture --------------------------------------------------------------------------------------------
case "$(cd "$(dirname "$OUT")" 2>/dev/null && pwd)/$(basename "$OUT")" in
  "$PWD"|"$PWD/."|/|"$HOME") echo "Refusing to empty --out $OUT" >&2; exit 2 ;;
esac
rm -rf "$OUT" build/screenshots/*.xcresult
mkdir -p "$OUT"
ABS_OUT="$(cd "$OUT" && pwd)"
# One run covers both appearances: each capture switches the simulator's appearance in place.
echo "== Capturing =="
TEST_RUNNER_SCREENSHOT_DIR="$ABS_OUT" \
TEST_RUNNER_SCREENSHOT_SCREENS="$SCREENS_CSV" \
TEST_RUNNER_SCREENSHOT_BACKEND_URL="$API_URL" \
TEST_RUNNER_SCREENSHOT_BACKEND_ANON_KEY="$ANON_KEY" \
TEST_RUNNER_SCREENSHOT_APPEARANCE="$APPEARANCE" \
TEST_RUNNER_SCREENSHOT_ORIENTATION="$ORIENTATION" \
TEST_RUNNER_SCREENSHOT_SCENARIO="$SCENARIO" \
TEST_RUNNER_SCREENSHOT_SCENARIO_USER_ID="$SCENARIO_ID" \
xcodebuild test-without-building \
  -xctestrun "$(ls "$DERIVED"/Build/Products/*.xctestrun | head -1)" \
  -destination "platform=iOS Simulator,id=$UDID" \
  -collect-test-diagnostics never \
  -only-testing:LoamUITests -skip-testing:LoamUITests/LoamUITests \
  -resultBundlePath build/screenshots/Screenshots.xcresult >build/screenshots/test.log 2>&1 \
  || { tail -40 build/screenshots/test.log; echo "Capture failed; result bundle: build/screenshots/Screenshots.xcresult" >&2; exit 1; }
printf '%s\n' "$SHA" "${SCENARIO:-baseline}" >"$ABS_OUT/.capture"

echo "== Done =="
ls -1 "$OUT"
echo "Next: scripts/screenshots/upload.sh <pr-number>"
