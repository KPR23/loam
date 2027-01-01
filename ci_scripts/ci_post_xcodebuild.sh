#!/bin/bash
# Xcode Cloud runs this after each xcodebuild action. After an archive it checks that unreleased
# features are left out (check-archive-features.sh), then uploads the dSYMs to
# Sentry, so crashes from TestFlight and App Store builds are symbolicated. Both workflows need
# SENTRY_AUTH_TOKEN, a Sentry organization token, as a secret environment variable. Loam RC
# archives are then uploaded to App Store Connect by upload-rc-archive.sh.
set -euo pipefail

[[ ${CI_XCODEBUILD_ACTION:-} == archive ]] || exit 0

"$(dirname "$0")/check-archive-features.sh"

if [[ -z ${SENTRY_AUTH_TOKEN:-} ]]; then
  echo "error: Set SENTRY_AUTH_TOKEN on this Xcode Cloud workflow; without it Sentry can't symbolicate this build's crashes." >&2
  exit 1
fi

# Pinned and checksum-verified.
version=3.8.4
sha256=b13d1efc827ba06b202e539c44e3ba3633b9b3f028e415de3392f320225ed91b
cli="$(mktemp -d)/sentry-cli"
curl --fail --silent --show-error --location --retry 3 --output "$cli" \
  "https://github.com/getsentry/sentry-cli/releases/download/$version/sentry-cli-Darwin-universal"
echo "$sha256  $cli" | shasum -a 256 -c -
chmod +x "$cli"

"$cli" debug-files upload --org kprs-lab --project apple-ios --include-sources "$CI_ARCHIVE_PATH/dSYMs"

# Loam RC has no Xcode Cloud product of its own, so its archives are uploaded from here.
"$(dirname "$0")/upload-rc-archive.sh"
