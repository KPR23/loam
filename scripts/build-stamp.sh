#!/bin/bash
# Xcode build phase (project.yml → "Stamp build info"): writes where a Dev or RC build came from into its
# Info.plist, so the app (Profile, bottom) and scripts/which-build.sh can tell which build is installed.
# App Store builds (LOAM_ENVIRONMENT = production) are left untouched.
#
# Keys: LoamBuildBranch, LoamBuildCommit (short SHA), LoamBuildDirty (uncommitted changes), LoamBuildWorktree
# (checkout folder name), LoamBuildDate (ISO 8601, UTC).
# The iMessage extension runs this too, only to get the app's CFBundleVersion.
# Debug builds also get a unique CFBundleVersion (<CURRENT_PROJECT_VERSION>.<unix time>), which devicectl
# reports for an app on a phone, and a line in ~/Library/Logs/Loam/builds.tsv that maps it back to the build.

set -uo pipefail

if [ "${LOAM_ENVIRONMENT:-production}" = production ]; then
  exit 0
fi
# GitHub Actions builds only feed the screenshot and test runs; a stamp there would change every screenshot of
# Profile's bottom on each run.
if [ -n "${GITHUB_ACTIONS:-}" ]; then
  exit 0
fi

PLIST="${TARGET_BUILD_DIR}/${INFOPLIST_PATH}"
[ -f "$PLIST" ] || { echo "warning: build-stamp: no Info.plist at $PLIST"; exit 0; }
cd "${SRCROOT:-.}" || exit 0

# Xcode Cloud checks out a detached commit and names the branch or tag in CI_* variables.
branch="${CI_BRANCH:-${CI_TAG:-}}"
[ -n "$branch" ] || branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
[ -n "$branch" ] || branch=unknown
commit="${CI_COMMIT:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}"
commit="${commit:0:7}"
dirty=false
# Uncommitted changes, new files that aren't ignored included.
if [ -n "$(git status --porcelain --untracked-files=normal 2>/dev/null)" ]; then
  dirty=true
fi
toplevel="$(git rev-parse --show-toplevel 2>/dev/null || echo "${SRCROOT:-$PWD}")"
worktree="$(basename "$toplevel")"
now="$(date +%s)"
date="$(date -u -r "$now" +%Y-%m-%dT%H:%M:%SZ)"

# A half-written stamp would name the wrong build, so a failed write fails the build.
set_string() { plutil -replace "$1" -string "$2" "$PLIST" || { echo "error: build-stamp: could not write $1 to $PLIST"; exit 1; }; }

# An extension's CFBundleVersion has to match the app's. The extension builds first, so it picks the
# number and leaves it for the app.
version_file="${BUILT_PRODUCTS_DIR:-$TARGET_BUILD_DIR}/loam-build-version"
if [ "${WRAPPER_EXTENSION:-}" = appex ]; then
  if [ "${CONFIGURATION:-}" = Debug ] && [ -z "${CI:-}" ]; then
    build_version="${CURRENT_PROJECT_VERSION:-1}.$now"
    set_string CFBundleVersion "$build_version"
    echo "$build_version" > "$version_file" || { echo "error: build-stamp: could not write $version_file"; exit 1; }
  fi
  exit 0
fi
set_string LoamBuildBranch "$branch"
set_string LoamBuildCommit "$commit"
set_string LoamBuildWorktree "$worktree"
set_string LoamBuildDate "$date"
plutil -replace LoamBuildDirty -bool "$dirty" "$PLIST" || { echo "error: build-stamp: could not write LoamBuildDirty to $PLIST"; exit 1; }

if [ "${CONFIGURATION:-}" = Debug ] && [ -z "${CI:-}" ]; then
  build_version="$(cat "$version_file" 2>/dev/null || echo "${CURRENT_PROJECT_VERSION:-1}.$now")"
  set_string CFBundleVersion "$build_version"
  log_dir="$HOME/Library/Logs/Loam"
  mkdir -p "$log_dir" 2>/dev/null \
    && printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$build_version" "$date" "${LOAM_BUNDLE_ID:-}" "$branch" "$commit" "$dirty" "$toplevel" \
      >> "$log_dir/builds.tsv"
fi

echo "Build stamp: $branch @ $commit$([ "$dirty" = true ] && echo '*') in $worktree, $date"
