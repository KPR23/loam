#!/usr/bin/env bash
# The CI checks that are quick to run locally: SwiftLint and the string catalogs.
# Run it before committing. It exits non-zero when CI would fail.
set -uo pipefail
cd "$(dirname "$0")/.."
status=0

if command -v swiftlint > /dev/null; then
  swiftlint lint --strict --quiet --no-cache || status=1
else
  echo "preflight: swiftlint is not installed (brew install swiftlint), lint not checked" >&2
  status=1
fi

if [[ -f scripts/check-localizations.py ]]; then
  python3 scripts/check-localizations.py || status=1
fi

[[ $status == 0 ]] && echo "preflight: ok"
exit $status
