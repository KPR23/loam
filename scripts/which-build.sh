#!/bin/bash
# Shows which Loam Dev / Loam RC build is installed on each booted simulator and connected iPhone: branch,
# commit (* = uncommitted changes), checkout folder and build time, from the stamp scripts/build-stamp.sh
# writes at build time. The same line is at the bottom of Profile in the app.
#
# Usage: scripts/which-build.sh [--log N]
#   --log N   Also list the last N Debug builds made on this Mac (default 0).
#
# Simulators are read directly. A phone's app can't be read from outside, so for a phone this looks up the
# app's build number (unique per Debug build) in ~/Library/Logs/Loam/builds.tsv, which only knows builds made
# on this Mac. RC builds from TestFlight show their TestFlight build number.

set -uo pipefail

LOG_LINES=0
while [ $# -gt 0 ]; do
  case "$1" in
    --log) LOG_LINES="$2"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option $1" >&2; exit 2 ;;
  esac
done

BUNDLES=(app.loam.Loam.dev app.loam.Loam.rc)
BUILD_LOG="$HOME/Library/Logs/Loam/builds.tsv"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

stamp_from_plist() {
  local plist="$1" key
  local -a values=()
  for key in LoamBuildBranch LoamBuildCommit LoamBuildDirty LoamBuildWorktree LoamBuildDate CFBundleVersion; do
    values+=("$(plutil -extract "$key" raw -o - "$plist" 2>/dev/null || true)")
  done
  if [ -z "${values[1]}" ]; then
    echo "no stamp (built before build-stamp.sh), build ${values[5]}"
    return
  fi
  local dirty=""; [ "${values[2]}" = true ] && dirty="*"
  echo "${values[0]} @ ${values[1]}$dirty · ${values[3]} · $(local_time "${values[4]}") (build ${values[5]})"
}

# ISO 8601 UTC -> local "Dec 4 17:42".
local_time() {
  local epoch
  epoch="$(TZ=UTC date -j -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null)" || { echo "$1"; return; }
  date -r "$epoch" '+%b %e %H:%M'
}

stamp_from_log() {
  local version="$1"
  [ -f "$BUILD_LOG" ] || { echo "build $version (no build log on this Mac)"; return; }
  local line matches
  matches="$(awk -F'\t' -v v="$version" '$1 == v' "$BUILD_LOG")"
  if [ -z "$matches" ]; then
    echo "build $version (not built on this Mac, or before build-stamp.sh)"
    return
  fi
  # Two worktrees that finish a build in the same second share a version; say so rather than guess.
  if [ "$(printf '%s\n' "$matches" | wc -l)" -gt 1 ]; then
    echo "build $version is ambiguous, built in the same second by: $(printf '%s\n' "$matches" | cut -f4,7 | tr '\t' ' ' | paste -sd ';' - | sed 's/;/; /g')"
    return
  fi
  line="$matches"
  IFS=$'\t' read -r _ date _ branch commit dirty toplevel <<< "$line"
  local mark=""; [ "$dirty" = true ] && mark="*"
  echo "$branch @ $commit$mark · $(basename "$toplevel") · $(local_time "$date") (build $version)"
}

echo "== Simulators =="
booted="$(xcrun simctl list devices booted -j 2>/dev/null | python3 -c '
import json, sys
for devices in json.load(sys.stdin)["devices"].values():
    for d in devices:
        if d.get("state") == "Booted":
            print(d["udid"] + "\t" + d["name"])
' 2>/dev/null)"
if [ -z "$booted" ]; then
  echo "  none booted"
else
  while IFS=$'\t' read -r udid name; do
    echo "  $name"
    for bundle in "${BUNDLES[@]}"; do
      app="$(xcrun simctl get_app_container "$udid" "$bundle" 2>/dev/null </dev/null)" || continue
      echo "    $bundle: $(stamp_from_plist "$app/Info.plist")"
    done
  done <<< "$booted"
fi

echo "== Phones =="
if ! xcrun devicectl list devices --json-output "$TMP/devices.json" >/dev/null 2>&1; then
  echo "  devicectl unavailable (needs Xcode 15+)"
else
  phones="$(python3 -c '
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    props = d.get("deviceProperties", {})
    hw = d.get("hardwareProperties", {})
    if hw.get("platform") != "iOS" or hw.get("reality") == "virtual":
        continue
    if d.get("connectionProperties", {}).get("tunnelState") == "unavailable":
        continue
    print(d["identifier"] + "\t" + props.get("name", "iPhone"))
' "$TMP/devices.json" 2>/dev/null)"
  if [ -z "$phones" ]; then
    echo "  none connected"
  else
    while IFS=$'\t' read -r id name; do
      echo "  $name"
      for bundle in "${BUNDLES[@]}"; do
        xcrun devicectl device info apps --device "$id" --bundle-id "$bundle" --json-output "$TMP/apps.json" >/dev/null 2>&1 </dev/null || continue
        version="$(python3 -c '
import json, sys
apps = json.load(open(sys.argv[1]))["result"].get("apps", [])
print(apps[0].get("bundleVersion", "") if apps else "")
' "$TMP/apps.json" 2>/dev/null)"
        [ -n "$version" ] || continue
        if [ "$bundle" = app.loam.Loam.dev ]; then
          echo "    $bundle: $(stamp_from_log "$version")"
        else
          echo "    $bundle: build $version (TestFlight, or an RC build run from Xcode)"
        fi
      done
    done <<< "$phones"
  fi
fi

if [ "$LOG_LINES" -gt 0 ] 2>/dev/null && [ -f "$BUILD_LOG" ]; then
  echo "== Last $LOG_LINES Debug builds on this Mac =="
  tail -n "$LOG_LINES" "$BUILD_LOG" | while IFS=$'\t' read -r version date bundle branch commit dirty toplevel; do
    mark=""; [ "$dirty" = true ] && mark="*"
    echo "  $(local_time "$date")  $branch @ $commit$mark  $(basename "$toplevel")  (build $version)"
  done
fi
