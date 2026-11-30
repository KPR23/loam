#!/bin/bash
# Posts the screenshots from capture.sh to a pull request as one comment (light and dark side by side).
# It writes the same comment the Screenshots workflow does and edits it in place on later runs, so the PR
# keeps a single screenshots comment. Use --print to get the markdown without posting.
#
# Usage: scripts/screenshots/upload.sh [--dir DIR] [--print] <pr-number>

set -euo pipefail
cd "$(dirname "$0")/../.."

DIR="build/screenshots/out"
PRINT=false
PR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) DIR="$2"; shift 2 ;;
    --print) PRINT=true; shift ;;
    *) PR="$1"; shift ;;
  esac
done
[ -n "$PR" ] || $PRINT || { echo "Usage: $0 [--dir DIR] [--print] <pr-number>" >&2; exit 2; }
ls "$DIR"/*-light.png >/dev/null 2>&1 || { echo "No *-light.png in $DIR. Run scripts/screenshots/capture.sh first." >&2; exit 1; }

sha="$(git rev-parse --short=8 HEAD)"
attach=()
body="$(mktemp)"
{
  echo '<!-- loam-screenshots -->'
  echo "Simulator screenshots at \`$sha\`, from the sample data in \`scripts/screenshots/seed.sql\`."
  echo
  echo '| Screen | Light | Dark |'
  echo '| --- | --- | --- |'
  for light in "$DIR"/*-light.png; do
    name="$(basename "$light" -light.png)"
    dark="$DIR/$name-dark.png"
    [ -f "$dark" ] || dark=""
    echo "| $name | ![$name light]($light) | ${dark:+![$name dark]($dark)} |"
    attach+=(--attach "$light"); [ -z "$dark" ] || attach+=(--attach "$dark")
  done
} > "$body"

if $PRINT; then cat "$body"; exit 0; fi
# Edit only the comment this script or the workflow posted before, never the last unrelated one.
existing="$(gh api "repos/{owner}/{repo}/issues/$PR/comments?per_page=100" --jq '[.[] | select(.body | startswith("<!-- loam-screenshots -->"))] | length')"
if [ "$existing" -gt 0 ]; then edit=(--edit-last); else edit=(); fi
gh pr comment "$PR" "${edit[@]}" --body-file "$body" "${attach[@]}"
