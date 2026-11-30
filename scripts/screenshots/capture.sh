#!/bin/bash
# Captures the PR screenshot flows on a local simulator, light and dark, against a local Supabase stack.
# The same flows as the Screenshots workflow (LoamUITests), without CI's wait: the app is built once into
# build/screenshots and reused, and the backend is the local stack, so no tunnel is involved.
#
# Usage: scripts/screenshots/capture.sh [options] [screen ...]
#   scripts/screenshots/capture.sh                       # the standard set (Expenses, Add expense, Balances, Activity, Profile)
#   scripts/screenshots/capture.sh profile-bottom friends # only those screens (add `standard` to keep the standard set)
#   scripts/screenshots/capture.sh --list                 # the screens that can be named
#
# Options:
#   --out DIR          Where the PNGs go (default build/screenshots/out). Emptied first.
#   --device NAME      Simulator device type to use (default: iPhone 17 Pro, or the first iPhone 1x that exists).
#   --appearance A     light, dark or both (default both).
#   --reseed           Reset the local database and load the sample data again.
#   --stop-backend     Stop the local Supabase stack when done, if this script started it.
#
# Needs Xcode, Docker and the Supabase CLI. Screen names follow RequestedScreenshots.swift.

set -euo pipefail
cd "$(dirname "$0")/../.."

OUT="build/screenshots/out"
DEVICE="${SCREENSHOT_DEVICE:-iPhone 17 Pro}"
APPEARANCES=(light dark)
RESEED=false
STOP_BACKEND=false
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
    --appearance)
      case "$2" in light|dark) APPEARANCES=("$2") ;; both) ;; *) echo "--appearance takes light, dark or both" >&2; exit 2 ;; esac
      shift 2 ;;
    --reseed) RESEED=true; shift ;;
    --stop-backend) STOP_BACKEND=true; shift ;;
    --list)
      grep -oE '^        "[a-z0-9-]+": \{' LoamUITests/RequestedScreenshots.swift | tr -d ' ":{'
      echo polish; echo standard
      exit 0 ;;
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "Unknown option $1" >&2; exit 2 ;;
    *) SCREENS+=("$(printf '%s' "$1" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9-')"); shift ;;
  esac
done
SCREENS_CSV="$(IFS=,; echo "${SCREENS[*]-}")"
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
# Stops the backend on any exit, failures included, but only one this script started.
cleanup() { if $STOP_BACKEND && $STARTED_BACKEND; then supabase stop --no-backup || true; fi; }
trap cleanup EXIT
eval "$(supabase status -o env | grep -E '^(API_URL|ANON_KEY)=')"

signed_in() {
  curl --silent --max-time 20 "$API_URL/auth/v1/token?grant_type=password" --header "apikey: $ANON_KEY" \
    --header 'Content-Type: application/json' \
    --data "{\"email\":\"$JULIA_EMAIL\",\"password\":\"$JULIA_PASSWORD\"}" | jq -e '.user.id' >/dev/null 2>&1
}
if $RESEED; then
  echo "== Resetting the database =="
  supabase db reset
fi
if ! signed_in; then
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
for name in [want, 'iPhone 17 Pro', 'iPhone 16 Pro']:
    for runtime in runtimes:
        for d in data['devices'][runtime]:
            if d['name'] == name:
                print(d['deviceTypeIdentifier'], runtime); sys.exit(0)
sys.exit('No suitable iPhone simulator found')
" "$DEVICE")"
  UDID="$(xcrun simctl create "$SIM_NAME" "$TYPE" "$RUNTIME")"
fi
echo "== Simulator $UDID =="
xcrun simctl bootstatus "$UDID" -b >/dev/null

# --- Build (incremental) --------------------------------------------------------------------------------
echo "== Building =="
build() {
  xcodebuild build-for-testing \
    -project Loam.xcodeproj -scheme Loam -configuration Debug \
    -destination "platform=iOS Simulator,id=$UDID" \
    -derivedDataPath "$DERIVED" \
    -skipPackagePluginValidation COMPILER_INDEX_STORE_ENABLE=NO \
    "LOAM_TEST_JULIA_USER_ID=$JULIA_ID" "LOAM_TEST_JULIA_EMAIL=$JULIA_EMAIL" "LOAM_TEST_JULIA_PASSWORD=$JULIA_PASSWORD" \
    "LOAM_TEST_PHILIP_USER_ID=$PHILIP_ID" "LOAM_TEST_PHILIP_EMAIL=$PHILIP_EMAIL" "LOAM_TEST_PHILIP_PASSWORD=$PHILIP_PASSWORD"
}
mkdir -p build/screenshots
if command -v xcpretty >/dev/null 2>&1; then build | xcpretty; else build >build/screenshots/build.log 2>&1 || { tail -40 build/screenshots/build.log; exit 1; }; fi

# --- Capture --------------------------------------------------------------------------------------------
rm -rf "$OUT" build/screenshots/*.xcresult
mkdir -p "$OUT"
ABS_OUT="$(cd "$OUT" && pwd)"
for appearance in "${APPEARANCES[@]}"; do
  echo "== Capturing $appearance =="
  xcrun simctl ui "$UDID" appearance "$appearance"
  TEST_RUNNER_SCREENSHOT_DIR="$ABS_OUT" \
  TEST_RUNNER_SCREENSHOT_SCREENS="$SCREENS_CSV" \
  TEST_RUNNER_SCREENSHOT_BACKEND_URL="$API_URL" \
  TEST_RUNNER_SCREENSHOT_BACKEND_ANON_KEY="$ANON_KEY" \
  TEST_RUNNER_SCREENSHOT_APPEARANCE="$appearance" \
  xcodebuild test-without-building \
    -project Loam.xcodeproj -scheme Loam \
    -destination "platform=iOS Simulator,id=$UDID" \
    -derivedDataPath "$DERIVED" \
    -collect-test-diagnostics never \
    -only-testing:LoamUITests -skip-testing:LoamUITests/LoamUITests \
    -resultBundlePath "build/screenshots/Screenshots-$appearance.xcresult" >"build/screenshots/test-$appearance.log" 2>&1 \
    || { tail -40 "build/screenshots/test-$appearance.log"; echo "Capture failed; result bundle: build/screenshots/Screenshots-$appearance.xcresult" >&2; exit 1; }
done

echo "== Done =="
ls -1 "$OUT"
echo "Next: scripts/screenshots/upload.sh <pr-number>"
