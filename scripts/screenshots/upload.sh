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
names="$(cd "$DIR" 2>/dev/null && ls -- *-light.png *-dark.png 2>/dev/null | sed -E 's/-(light|dark)\.png$//' | sort -u)" || true
[ -n "$names" ] || { echo "No screenshots in $DIR. Run scripts/screenshots/capture.sh first." >&2; exit 1; }

sha="$(git rev-parse --short=8 HEAD)"
attach=()
body="$(mktemp)"
{
  echo '<!-- loam-screenshots -->'
  echo "Simulator screenshots at \`$sha\`, from the sample data in \`scripts/screenshots/seed.sql\`."
  echo
  echo '| Screen | Light | Dark |'
  echo '| --- | --- | --- |'
  while read -r name; do
    row="| $name |"
    for appearance in light dark; do
      file="$DIR/$name-$appearance.png"
      if [ -f "$file" ]; then row="$row ![$name $appearance]($file) |"; attach+=(--attach "$file"); else row="$row |"; fi
    done
    echo "$row"
  done <<< "$names"
} > "$body"

if $PRINT; then cat "$body"; exit 0; fi
gh pr comment --help | grep -q -- '--attach' || { echo "This gh can't attach images; update it (brew upgrade gh)." >&2; exit 1; }
# Same as the Screenshots workflow: update the marker comment in place (or post the first one), then copy
# its table into the marked block of the PR description.
existing="$(gh api --paginate "repos/{owner}/{repo}/issues/$PR/comments?per_page=100" \
  --jq '([.[] | select(.body | startswith("<!-- loam-screenshots -->"))] | sort_by(.id) | last | .id) // empty')"
url="$(gh pr comment "$PR" --body-file "$body" "${attach[@]}")"
staging_id="${url##*#issuecomment-}"
[[ $staging_id =~ ^[0-9]+$ ]] || { echo "No comment id in '$url'" >&2; exit 1; }
hosted="$(mktemp)"
gh api "repos/{owner}/{repo}/issues/comments/$staging_id" --jq .body > "$hosted"
if [ -n "$existing" ]; then
  gh api -X PATCH "repos/{owner}/{repo}/issues/comments/$existing" -F body=@"$hosted" >/dev/null
  gh api -X DELETE "repos/{owner}/{repo}/issues/comments/$staging_id" >/dev/null
  id="$existing"
  gh api --paginate "repos/{owner}/{repo}/issues/$PR/comments?per_page=100" \
    --jq ".[] | select(.body | startswith(\"<!-- loam-screenshots -->\")) | select(.id != $existing) | .id" \
    | while read -r dup; do gh api -X DELETE "repos/{owner}/{repo}/issues/comments/$dup" >/dev/null || true; done
else
  id="$staging_id"
fi

tmp="$(mktemp -d)"
cp "$hosted" "$tmp/hosted.md"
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
