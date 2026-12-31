#!/usr/bin/env bash
# Lets Claude test the installed app in a booted simulator and leaves report.md and shots/ in the output folder.
# The QA workflow (.github/workflows/qa.yml) runs it on an rc tag; it needs CLAUDE_CODE_OAUTH_TOKEN.
#
#   scripts/qa/run.sh <simulator udid> <bundle id> <output folder>
set -euo pipefail

udid="${1:?simulator udid}"
bundle="${2:?bundle id}"
out="${3:?output folder}"
repo="$(cd "$(dirname "$0")/../.." && pwd)"
mkdir -p "$out/shots"
out="$(cd "$out" && pwd)"

released="$(git -C "$repo" tag --list 'v*' --sort=-version:refname | head -n 1)"
{
  echo "# Changes since ${released:-the beginning}"
  git -C "$repo" log --reverse --no-merges --format='%n## %s%n%b' "${released:+$released..}HEAD" -- Loam LoamMessages supabase
  printf '\n# Files\n\n'
  [[ -z $released ]] || git -C "$repo" diff --stat=160 "$released" HEAD -- Loam LoamMessages supabase ':!*.xcstrings'
} > "$out/changes.md"

# -uiTesting keeps the session in memory, which an unsigned build needs, and sends nothing to Sentry.
# It lives where Claude can't write: the output is public, so Claude must not be able to run commands of its own.
bin="$(mktemp -d)"
cat > "$bin/open-app.sh" <<SCRIPT
#!/usr/bin/env bash
[[ -z \${CLAUDE_CODE_OAUTH_TOKEN:-} ]] || { echo "The Claude token reached a command, so this stops here" >&2; exit 1; }
language=en region=en_US
[[ \${1:-} == pl ]] && language=pl region=pl_PL
exec agent-device open "$bundle" --platform ios --udid "$udid" --relaunch \\
  --launch-args -uiTesting --launch-args -AppleLanguages --launch-args "(\$language)" --launch-args -AppleLocale --launch-args "\$region"
SCRIPT
chmod 555 "$bin/open-app.sh" "$bin"

# Run outside the repository, so its instructions for coding agents aren't loaded.
cd "$out"
status=0
# The scrub keeps the token out of the commands Claude runs.
CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1 claude --print "$(sed "s|\./open-app\.sh|$bin/open-app.sh|g" "$repo/scripts/qa/prompt.md")

The repository is at $repo." \
  --model "${QA_MODEL:-sonnet}" \
  --add-dir "$repo" \
  --setting-sources user --strict-mcp-config --no-session-persistence \
  --allowedTools "Bash(agent-device:*)" "Bash($bin/open-app.sh:*)" "Bash(date:*)" Read Grep Glob "Edit(./report.md)" \
  --disallowedTools WebFetch WebSearch Agent \
  --output-format stream-json --verbose \
  | jq --unbuffered -r '
      if .type == "assistant" then .message.content[]
        | if .type == "text" then "» " + .text
          elif .type == "tool_use" then "$ " + ((.input.command // .input.file_path // .name) | tostring | .[0:300])
          else empty end
      elif .type == "result" then "Finished: \(.subtype), \(.num_turns) turns, \((.duration_ms // 0) / 60000 | floor) min"
      else empty end' || status=$?

[[ -s report.md ]] || { echo "Claude left no report" >&2; exit 1; }
exit "$status"
