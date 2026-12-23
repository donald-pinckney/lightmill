#!/usr/bin/env bash
# Upgrades a copy of a library and compares every edit's picture, sidecar for darktable and
# undo steps with what they were. Prints the time, the sizes and how many edits differ, and
# nothing about the photos.
#
#   tools/check-upgrade.sh <a copy of lightmill.db> [<a folder of proxies>]
#
# It changes the library it's given, so give it a copy, made while Lightmill isn't running.
# With the app's folder of proxies (it's only read), edits are compared on the photos
# themselves; without, on a made-up picture.
set -euo pipefail
library="$(cd "$(dirname "${1:?usage: tools/check-upgrade.sh <a copy of lightmill.db> [<proxies>]}")" && pwd)/$(basename "$1")"
[ -f "$library" ] || { echo "There's no $library." >&2; exit 1; }
proxies="${2:+$(cd "$2" && pwd)}"
cd "$(dirname "$0")/../LightmillCore"
swift build --build-tests -j 3 >&2
LIGHTMILL_CHECK_UPGRADE="$library" LIGHTMILL_CHECK_PROXIES="$proxies" swift test --skip-build --filter UpgradeCheckTests 2>&1 |
  { grep -E "^CHECK|error:" | sed 's/^CHECK: //' || true; }
exit "${PIPESTATUS[0]}"
