#!/bin/bash
# Called from ci_post_xcodebuild.sh after an archive. Fails an App Store or Loam RC archive that contains
# a feature Loam/Config/Features.xcconfig leaves out, so App Review never gets one by accident and Loam RC tests
# what ships.
set -euo pipefail

bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:CFBundleIdentifier' "$CI_ARCHIVE_PATH/Info.plist")"
[[ $bundle_id == app.loam.Loam || $bundle_id == app.loam.Loam.rc ]] || exit 0

config="$(dirname "$0")/../Loam/Config/Features.xcconfig"
app="$CI_ARCHIVE_PATH/Products/Applications/Loam.app"
[[ -f $app/Loam ]] || { echo "error: No app at $app" >&2; exit 1; }

if grep -qE '^EXCLUDED_SOURCE_FILE_NAMES *=.*LoamMessages\.appex' "$config" && [[ -e $app/PlugIns/LoamMessages.appex ]]; then
  echo "error: Features.xcconfig leaves out the iMessage app, but the archive contains it." >&2
  exit 1
fi

if ! grep -qE '^LOAM_FEATURES *=.*ASK_LOAM' "$config"; then
  # Counts every match instead of stopping at the first, which would break the pipe under pipefail.
  found="$(strings -a "$app/Loam" | grep -c AskLoam || true)"
  if [[ $found != 0 ]]; then
    echo "error: Features.xcconfig leaves out Ask Loam, but the archive contains its code." >&2
    exit 1
  fi
fi

echo "The $bundle_id archive holds only the features Features.xcconfig allows."
