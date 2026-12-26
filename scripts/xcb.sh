#!/bin/bash
# Builds and tests Loam for agents and terminals. Every run in a checkout uses the same DerivedData
# (build/DerivedData), so only the first build is cold. Prints errors, failed tests and the result, keeps
# the full log in build/xcb.log, and exits with xcodebuild's status.
#
# Only one xcb.sh runs xcodebuild at a time on the whole Mac, across checkouts and sessions: the others wait
# their turn. Runs that overlap take about three times as long and can leave the simulator unresponsive.
#
# Usage: scripts/xcb.sh <command> [extra xcodebuild arguments]
#   scripts/xcb.sh build
#   scripts/xcb.sh test -only-testing:LoamTests       # build, then test
#   scripts/xcb.sh retest -only-testing:LoamTests     # test the last build again, no rebuild
#
# Test runs on the same simulator wait for each other. A test run that found its simulator shut down shuts
# it down again afterwards, to give the memory back; XCB_KEEP_BOOTED=1 leaves it booted.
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
# One run at a time, on the whole Mac, so the lock lives outside the checkout. That also keeps two calls in
# one checkout off each other's log and DerivedData. The lock is released when this script exits, however
# it exits. The file's content only names the holder, for whoever waits.
LOCK="${XCB_LOCK:-$HOME/Library/Caches/Loam/xcb.lock}"
mkdir -p "$(dirname "$LOCK")" || exit 1
exec 9>> "$LOCK"
python3 -c '
import fcntl, sys
lock, checkout, command = sys.argv[1:]
try:
    fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    with open(lock) as f:
        holder = f.read().strip() or "another checkout"
    print(f"Waiting for the xcb.sh run in {holder} to finish", file=sys.stderr, flush=True)
    fcntl.flock(9, fcntl.LOCK_EX)
with open(lock, "w") as f:
    f.write(f"{checkout} ({command})\n")
' "$LOCK" "$PWD" "$COMMAND" || exit 1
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
    "$@" >> "$LOG" 2>&1 8>&- 9>&- || status=$?
  if [ "$status" -ne 0 ]; then
    # Compiler errors and failed tests. If xcodebuild failed some other way, show the end of the log.
    grep -E "(^|: )(fatal )?error:|^Test Case .* failed|^Failing tests:|^Testing failed:" "$LOG" \
      | sort -u | head -50 | grep . || tail -30 "$LOG"
    echo "xcodebuild $action FAILED (exit $status) after $((SECONDS - start))s. Full log: $LOG"
    exit "$status"
  fi
  echo "xcodebuild $action succeeded in $((SECONDS - start))s. Full log: $LOG"
}

# Two test runs on one simulator kill each other, so test runs take turns on it, across checkouts. Booted
# simulators hold gigabytes between runs, so a run that finds its simulator shut down shuts it down again.
BOOT_UDID=""
use_simulator() {
  local udid dir
  udid=$(printf '%s' "$DESTINATION" | tr ',' '\n' | sed -n 's/^id=//p')
  if [ -z "$udid" ]; then
    # A simulator picked by name would skip the lock and could be shut down under its own tests.
    case "$DESTINATION" in
      *Simulator*name=*|*name=*Simulator*)
        echo "Test on a simulator by id: set XCB_DEVICE to its name, or XCB_DESTINATION=\"id=<udid>\"" >&2
        exit 2 ;;
    esac
    return 0
  fi
  dir="${XCB_SIM_LOCKS:-$HOME/Library/Caches/Loam}"
  mkdir -p "$dir" || exit 1
  # Held until this script exits, so it covers the shutdown too.
  exec 8>> "$dir/sim-$udid.lock"
  python3 -c '
import fcntl, sys
try:
    fcntl.flock(8, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    print("Waiting for another test run on this simulator to finish", file=sys.stderr, flush=True)
    fcntl.flock(8, fcntl.LOCK_EX)
' || exit 1
  [ -z "${XCB_KEEP_BOOTED:-}" ] || return 0
  # A phone's udid isn't listed by simctl, so it is never touched.
  xcrun simctl list devices | grep -F "($udid)" | grep -q "(Shutdown)" || return 0
  BOOT_UDID="$udid"
  trap "xcrun simctl shutdown '$udid' >/dev/null 2>&1 || true" EXIT
}
case "$COMMAND" in test|retest) use_simulator ;; esac

# Waits for the boot before testing: the test runner can fail to launch on a simulator that is still booting.
test_without_building() {
  if [ -n "$BOOT_UDID" ]; then
    xcrun simctl bootstatus "$BOOT_UDID" -b >> "$LOG" 2>&1 8>&- 9>&- || true
  fi
  run test-without-building "$@"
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
    test_without_building "$@"
    ;;
  retest) test_without_building "$@" ;;
esac
