#!/bin/bash
# Puts the screenshots from capture.sh into a pull request's description (light and dark side by side),
# the same way the Screenshots workflow does: a short-lived comment uploads the images, and their table
# replaces the collapsed section of the description. Use --print to get the markdown without posting.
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
count=0
body="$(mktemp)"
{
  echo '<!-- loam-screenshots -->'
  echo '| Screen | Light | Dark |'
  echo '| --- | --- | --- |'
  while read -r name; do
    row="| $name |"
    for appearance in light dark; do
      file="$DIR/$name-$appearance.png"
      if [ -f "$file" ]; then row="$row ![$name $appearance]($file) |"; attach+=(--attach "$file"); else row="$row |"; fi
    done
    echo "$row"
    count=$((count + 1))
  done <<< "$names"
} > "$body"
screens="$count screens"
[ "$count" = 1 ] && screens="1 screen"
export SUMMARY="${screens}, light and dark, at <code>${sha}</code> (sample data from <code>scripts/screenshots/seed.sql</code>)"

if $PRINT; then cat "$body"; exit 0; fi
gh pr comment --help | grep -q -- '--attach' || { echo "This gh can't attach images; update it (brew upgrade gh)." >&2; exit 1; }
# Same as the Screenshots workflow: a comment uploads the images, its hosted table replaces the collapsed
# section of the description, and every screenshot comment (this one and any older ones) is deleted. The
# hosted images stay up after their comment is gone.
url="$(gh pr comment "$PR" --body-file "$body" "${attach[@]}")"
staging_id="${url##*#issuecomment-}"
[[ $staging_id =~ ^[0-9]+$ ]] || { echo "No comment id in '$url'" >&2; exit 1; }
remove_comments() {
  gh api --paginate "repos/{owner}/{repo}/issues/$PR/comments?per_page=100" \
    --jq '.[] | select(.body | startswith("<!-- loam-screenshots -->")) | .id' \
    | while read -r id; do gh api -X DELETE "repos/{owner}/{repo}/issues/comments/$id" >/dev/null || true; done
}
trap remove_comments EXIT
tmp="$(mktemp -d)"
gh api "repos/{owner}/{repo}/issues/comments/$staging_id" --jq .body > "$tmp/hosted.md"
if grep -qF "]($DIR/" "$tmp/hosted.md"; then
  echo "The images didn't upload" >&2
  exit 1
fi
gh api "repos/{owner}/{repo}/pulls/$PR" --jq '.body // ""' > "$tmp/body.md"
python3 - "$tmp" <<'PY'
import os, re, sys
d = sys.argv[1]
hosted = open(f"{d}/hosted.md").read().replace("\r", "")
table = "\n".join(l for l in hosted.splitlines() if not l.startswith("<!-- loam-screenshots -->")).strip()
block = (
    "<!-- loam-screenshots:start -->\n## Screenshots\n\n<details>\n"
    f"<summary>{os.environ['SUMMARY']}</summary>\n\n{table}\n\n</details>\n"
    "<!-- loam-screenshots:end -->"
)
body = open(f"{d}/body.md").read().replace("\r", "")
pattern = re.compile(r"<!-- loam-screenshots:start -->.*?<!-- loam-screenshots:end -->", re.S)
body = pattern.sub(lambda _: block, body, count=1) if pattern.search(body) else body.rstrip() + "\n\n" + block + "\n"
open(f"{d}/body.md", "w").write(body)
PY
gh api -X PATCH "repos/{owner}/{repo}/pulls/$PR" -F body=@"$tmp/body.md" >/dev/null
echo "Updated the screenshots in PR #$PR's description."
