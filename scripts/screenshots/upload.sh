#!/bin/bash
# Puts the screenshots from capture.sh into a pull request's description (light and dark side by side),
# the same way the Screenshots workflow does: a comment hosts the images and the table goes into a marked
# block of the description. Use --print to get the markdown without posting.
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
gh pr comment --help | grep -q -- '--attach' || { echo "This gh can't attach images; update it (brew upgrade gh)." >&2; exit 1; }
# Same as the Screenshots workflow: a fresh comment hosts the images (replacing the previous one), then
# its table goes into the marked block of the PR description.
old="$(gh api "repos/{owner}/{repo}/issues/$PR/comments?per_page=100" --jq '.[] | select(.body | startswith("<!-- loam-screenshots -->")) | .id')"
gh pr comment "$PR" --body-file "$body" "${attach[@]}"
for id in $old; do gh api -X DELETE "repos/{owner}/{repo}/issues/comments/$id" >/dev/null || true; done

tmp="$(mktemp -d)"
gh api "repos/{owner}/{repo}/issues/$PR/comments?per_page=100" \
  --jq '[.[] | select(.body | startswith("<!-- loam-screenshots -->"))] | last | .body' > "$tmp/hosted.md"
gh api "repos/{owner}/{repo}/pulls/$PR" --jq '.body // ""' > "$tmp/body.md"
python3 - "$tmp" <<'PY'
import re, sys
d = sys.argv[1]
hosted = open(f"{d}/hosted.md").read().replace("\r", "")
table = "\n".join(l for l in hosted.splitlines() if not l.startswith("<!-- loam-screenshots -->")).strip()
block = f"<!-- loam-screenshots:start -->\n## Screenshots\n\n{table}\n<!-- loam-screenshots:end -->"
body = open(f"{d}/body.md").read().replace("\r", "")
pattern = re.compile(r"<!-- loam-screenshots:start -->.*?<!-- loam-screenshots:end -->", re.S)
body = pattern.sub(lambda _: block, body, count=1) if pattern.search(body) else body.rstrip() + "\n\n" + block + "\n"
open(f"{d}/body.md", "w").write(body)
PY
gh api -X PATCH "repos/{owner}/{repo}/pulls/$PR" -F body=@"$tmp/body.md" >/dev/null
echo "Updated the screenshots in PR #$PR's description."
