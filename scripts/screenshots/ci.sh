#!/bin/bash
# Takes a pull request's screenshots in CI (the Screenshots workflow) instead of on this Mac, waits for the run
# and downloads the PNGs. The run also puts them in the PR description, like a run started by the label.
# Nothing builds locally, so this is the light way to get screenshots; capture.sh is the offline fallback.
#
# Usage: scripts/screenshots/ci.sh [options] <pr> [screen ...]
#   scripts/screenshots/ci.sh 270                        # the PR's `Screenshots:` line, or the standard set
#   scripts/screenshots/ci.sh 270 profile-bottom friends # only those screens (add `standard` for the standard set too)
#
# Options:
#   --out DIR    Where the PNGs go (default build/screenshots/out). Emptied first.
#   --scenario NAME  Sample data from scenarios.tsv (pending, month-up, …) instead of the baseline.
#   --no-wait    Start the run and print its URL without waiting or downloading.
#
# Needs the gh CLI signed in with access to the repository. Screen names follow RequestedScreenshots.swift
# (`capture.sh --list`). The PR must be open and its branch must be in this repository.

set -euo pipefail
cd "$(dirname "$0")/../.."

OUT="build/screenshots/out"
WAIT=true
SCENARIO=""
PR=""
SCREENS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --out) [ $# -ge 2 ] || { echo "--out needs a directory" >&2; exit 2; }; OUT="$2"; shift 2 ;;
    --no-wait) WAIT=false; shift ;;
    --scenario) SCENARIO="$(printf '%s' "$2" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9-')"; shift 2 ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "Unknown option $1" >&2; exit 2 ;;
    *)
      if [ -z "$PR" ]; then PR="${1#\#}"; else SCREENS+=("$(printf '%s' "$1" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9-')"); fi
      shift ;;
  esac
done
[[ $PR =~ ^[0-9]+$ ]] || { echo "Usage: $0 [--out DIR] [--no-wait] <pr> [screen ...]" >&2; exit 2; }
SCREENS_CSV="$(IFS=,; echo "${SCREENS[*]-}")"
command -v gh >/dev/null || { echo "Missing gh" >&2; exit 1; }

REPO="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
WORKFLOW=screenshots.yml
TITLE="Screenshots for #$PR"

# Runs that existed before this one, so the new run can be told apart (workflow_dispatch returns no run id).
before="$(gh run list --repo "$REPO" --workflow "$WORKFLOW" --event workflow_dispatch --limit 50 --json databaseId --jq '.[].databaseId' | sort)"

echo "== Starting $TITLE${SCREENS_CSV:+ ($SCREENS_CSV)}${SCENARIO:+, scenario $SCENARIO} =="
# Inputs main's workflow doesn't declare are rejected, so the scenario goes only when one is asked for.
inputs=(-f "pr=$PR" -f "screens=$SCREENS_CSV")
[ -n "$SCENARIO" ] && inputs+=(-f "scenario=$SCENARIO")
gh workflow run "$WORKFLOW" --repo "$REPO" --ref main "${inputs[@]}"

run_id=""
for _ in $(seq 30); do
  sleep 2
  run_id="$(gh run list --repo "$REPO" --workflow "$WORKFLOW" --event workflow_dispatch --limit 20 \
    --json databaseId,displayTitle --jq ".[] | select(.displayTitle == \"$TITLE\") | .databaseId" \
    | sort | comm -13 <(printf '%s\n' "$before") - | tail -1)"
  [ -n "$run_id" ] && break
done
[ -n "$run_id" ] || { echo "The run did not show up; check https://github.com/$REPO/actions/workflows/$WORKFLOW" >&2; exit 1; }
url="https://github.com/$REPO/actions/runs/$run_id"
echo "Run: $url"
$WAIT || exit 0

# Prints a dot a minute rather than gh's full-screen job view, so the output stays readable in a log.
start=$SECONDS
while :; do
  read -r status conclusion <<< "$(gh run view "$run_id" --repo "$REPO" --json status,conclusion --jq '"\(.status) \(.conclusion)"')"
  [ "$status" = completed ] && break
  sleep 20
  printf '.'
done
echo
echo "== $conclusion after $(( (SECONDS - start) / 60 )) min =="

case "$(cd "$(dirname "$OUT")" 2>/dev/null && pwd)/$(basename "$OUT")" in
  "$PWD"|"$PWD/."|/|"$HOME") echo "Refusing to empty --out $OUT" >&2; exit 2 ;;
esac
# Download next to --out first, so a cancelled or failed run never wipes the previous screenshots.
mkdir -p "$(dirname "$OUT")"
tmp="$(mktemp -d "$(dirname "$OUT")/.screenshots.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
if gh run download "$run_id" --repo "$REPO" --name screenshots --dir "$tmp" && compgen -G "$tmp/*.png" >/dev/null; then
  rm -rf "$OUT"
  mv "$tmp" "$OUT"
  ls -1 "$OUT"
else
  echo "No screenshots were downloaded; $OUT is unchanged." >&2
  if [ "$conclusion" = success ]; then conclusion="success, but the download failed"; fi
fi
[ "$conclusion" = success ] || { echo "The run did not succeed ($conclusion): $url" >&2; exit 1; }
