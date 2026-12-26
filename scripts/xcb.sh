#!/bin/bash
# Builds and tests Loam for agents and terminals. Every run in a checkout uses the same DerivedData
# (build/DerivedData), so only the first build is cold. Prints errors, failed tests and the result, keeps
# the full log in build/xcb.log, and exits with xcodebuild's status.
#
# Usage: scripts/xcb.sh <command> [extra xcodebuild arguments]
#   scripts/xcb.sh build
#   scripts/xcb.sh test -only-testing:LoamTests       # build, then test
#   scripts/xcb.sh retest -only-testing:LoamTests     # test the last build again, no rebuild
#
# XCB_DEVICE picks the simulator (default "iPhone 18 Pro"). XCB_DESTINATION replaces the whole
# destination, e.g. XCB_DESTINATION="id=<phone udid>" scripts/xcb.sh build

set -uo pipefail

usage() {
  sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-2}"
}

COMMAND="${1:-}"
case "$COMMAND" in
  build|test|retest) shift ;;
  -h|--help) usage 0 ;;
  *) usage ;;
esac

cd "$(dirname "$0")/.." || exit 1
DERIVED_DATA="build/DerivedData"
LOG="build/xcb.log"

# Prints the UDID of the available device named "$1" on the newest iOS runtime.
find_device() {
  xcrun simctl list devices available --json | python3 -c '
import json, re, sys
data = json.load(sys.stdin)
def version(runtime):
    return [int(n) for n in re.findall(r"\d+", runtime.rsplit(".", 1)[-1])]
for runtime in sorted(data["devices"], key=version, reverse=True):
    if ".iOS-" not in runtime:
        continue
    for d in data["devices"][runtime]:
        if d["name"] == sys.argv[1]:
            print(d["udid"])
            sys.exit(0)
' "$1"
}

DESTINATION="${XCB_DESTINATION:-}"
if [ -z "$DESTINATION" ]; then
  DEVICE="${XCB_DEVICE:-iPhone 18 Pro}"
  UDID=$(find_device "$DEVICE")
  if [ -z "$UDID" ]; then
    echo "No available simulator named '$DEVICE'. Set XCB_DEVICE to one from: xcrun simctl list devices available" >&2
    exit 1
  fi
  DESTINATION="id=$UDID"
fi

mkdir -p build
# One call at a time in a checkout: two would share the log and DerivedData. The lock is released when
# this script exits, however it exits.
exec 9> build/xcb.lock
python3 -c '
import fcntl, sys
try:
    fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    print("Waiting for another xcb.sh run in this checkout to finish", file=sys.stderr, flush=True)
    fcntl.flock(9, fcntl.LOCK_EX)
' || exit 1
: > "$LOG"

# run <xcodebuild action> [arguments]
run() {
  local action="$1" status=0 start=$SECONDS
  shift
  xcodebuild "$action" \
    -project Loam.xcodeproj \
    -scheme Loam \
    -configuration Debug \
    -destination "$DESTINATION" \
    -derivedDataPath "$DERIVED_DATA" \
    COMPILER_INDEX_STORE_ENABLE=NO \
    "$@" >> "$LOG" 2>&1 9>&- || status=$?
  if [ "$status" -ne 0 ]; then
    # Compiler errors and failed tests. If xcodebuild failed some other way, show the end of the log.
    grep -E "(^|: )(fatal )?error:|^Test Case .* failed|^Failing tests:|^Testing failed:" "$LOG" \
      | sort -u | head -50 | grep . || tail -30 "$LOG"
    echo "xcodebuild $action FAILED (exit $status) after $((SECONDS - start))s. Full log: $LOG"
    exit "$status"
  fi
  echo "xcodebuild $action succeeded in $((SECONDS - start))s. Full log: $LOG"
}

case "$COMMAND" in
  build) run build "$@" ;;
  test)
    # The result bundle is for the test run; the build would create it first and the test would refuse it.
    build_args=()
    skip=false
    for arg in "$@"; do
      if $skip; then skip=false
      elif [ "$arg" = -resultBundlePath ]; then skip=true
      else build_args+=("$arg")
      fi
    done
    # ${a[@]+...}: macOS bash 3.2 treats an empty array as unset under `set -u`.
    run build-for-testing ${build_args[@]+"${build_args[@]}"}
    run test-without-building "$@"
    ;;
  retest) run test-without-building "$@" ;;
esac
