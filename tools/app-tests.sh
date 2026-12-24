#!/usr/bin/env bash
# Tests of the app's own code for the library and editing a photo (App/Tests), on a Mac. Each
# has a library of its own in a temporary folder. The bundle is run by itself, like the engine's
# tests: no app, no window, no debugger, and nothing that asks for a password.
#
#   tools/app-tests.sh                                          all of them
#   tools/app-tests.sh LightmillAppTests.EditSessionTests/testOpening    one class, or one test
#
# BUILD=folder uses that build folder (Xcode's derived data) instead of .build/app-tests.
set -euo pipefail
cd "$(dirname "$0")/.."
build="${BUILD:-$PWD/.build/app-tests}" log="${TMPDIR:-/tmp}/lightmill-app-tests.log"

xcodegen generate >/dev/null
if ! xcodebuild -project Lightmill.xcodeproj -scheme LightmillAppTests -configuration Debug -destination 'platform=macOS' \
    -derivedDataPath "$build" CODE_SIGNING_ALLOWED=NO build-for-testing >"$log" 2>&1; then
  grep -E "error:" "$log" | sort -u | head -20 >&2 || true
  echo "The app tests didn't build (full log: $log)." >&2; exit 1
fi

# Another home folder and nothing of the environment, so that whatever finds the user's library,
# settings or keys by itself doesn't find the real ones. The tests don't run in the real home.
home="$(mktemp -d)"
trap 'rm -rf "$home"' EXIT
mkdir -p "$home/Library/Application Support" "$home/Library/Caches" "$home/Library/Preferences" "$home/Documents"
rc=0
env -i HOME="$home" CFFIXED_USER_HOME="$home" PATH=/usr/bin:/bin NSUnbufferedIO=YES MTL_DEBUG_LAYER=1 "$(xcrun -f xctest)" \
  -XCTest "${1:-All}" "$build/Build/Products/Debug/LightmillAppTests.xctest" >"$log" 2>&1 || rc=$?
ran="$(grep -E "Executed [1-9][0-9]* tests?, with 0 failures" "$log" | tail -1 || true)"
if [ $rc != 0 ] || [ -z "$ran" ] || grep -qE "error:|Fatal error" "$log"; then
  grep -E "error:|Fatal error" "$log" | sort -u | head -20 >&2 || true
  echo "The app tests failed (full log: $log)." >&2; exit 1
fi
echo "App tests passed:$(sed -E 's/ \(0 unexpected\)//; s/^[[:space:]]*/ /' <<<"$ran")."
