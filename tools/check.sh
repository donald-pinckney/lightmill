#!/usr/bin/env bash
# Everything that verifies a change, on a Mac: run it when a change needs it (the engine,
# the pipeline, the apps), and tools/release-alpha.sh runs it before every release. Pull
# requests get only the quick checks in CI (.github/workflows/checks.yml); the engine's
# tests on Linux are the Full tests workflow.
#
#   tools/check.sh            the quick checks, the GPU kernels' committed outputs against
#                             Kernels.slang, the engine's tests (Apple tests included), both
#                             apps built, and the tests of the apps' own code
#   tools/check.sh --quick    only the quick checks (what CI runs), in a second or two
#   tools/check.sh --full     with every random trial of the engine's tests, not a quarter of
#                             them (as before a release, and on GitHub)
set -euo pipefail
cd "$(dirname "$0")/.."
quick=0; [ "${1:-}" = "--quick" ] && quick=1
if [ "${1:-}" = "--full" ]; then export LIGHTMILL_FULL_TESTS=1; fi
start=$SECONDS
step() { printf '\n== %s\n' "$1"; }

step "Quick checks"
tools/check-local-only.sh
python3 tools/i18n/sync.py --check
python3 tools/test_changelog.py 2>&1 | tail -1
python3 tools/changelog.py check
[ $quick = 1 ] && { echo; echo "Quick checks passed ($((SECONDS - start)) s)."; exit 0; }

step "Shader outputs match Kernels.slang"
# The kernels compiled again with the pinned slangc must be what's committed, so a kernel
# change can't ship with stale Metal or SPIR-V.
shaders="$(mktemp -d)"
OUT="$shaders" LightmillCore/Shaders/build.sh >/dev/null
if ! diff -rq LightmillCore/Sources/LightmillGPU/Kernels "$shaders" >&2; then
  rm -rf "$shaders"
  echo "The committed kernels differ from Kernels.slang: run LightmillCore/Shaders/build.sh and commit its outputs." >&2; exit 1
fi
rm -rf "$shaders"
echo "Shader outputs match."

step "Engine tests (with Metal's validation layer)"
log="${TMPDIR:-/tmp}/lightmill-check-tests.log"
rc=0; (cd LightmillCore && MTL_DEBUG_LAYER=1 swift test --parallel >"$log" 2>&1) || rc=$?
if [ $rc != 0 ] || grep -qE "error:|with [1-9][0-9]* failures|Fatal error" "$log"; then
  grep -E "error:|Fatal error" "$log" | sort -u | head -20 >&2
  echo "Engine tests failed (full log: $log)." >&2; exit 1
fi
echo "Engine tests passed (log: $log)."

step "Apps build (Mac, iOS Simulator)"
# Kept for the next time, except the apps themselves (below).
dd="$PWD/.build/check"
xcodegen generate >/dev/null
xcodebuild -project Lightmill.xcodeproj -scheme LightmillMac -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$dd/mac" CODE_SIGNING_ALLOWED=NO build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
xcodebuild -project Lightmill.xcodeproj -scheme Lightmill -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$dd/ios" CODE_SIGNING_ALLOWED=NO build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"

step "App tests (the library and editing, without the app)"
BUILD="$dd/mac" tools/app-tests.sh
# So no stray copies are left for Launch Services to find.
find "$dd" -name '*.app' -type d -prune -exec rm -rf {} +

echo; echo "All checks passed ($((SECONDS - start)) s)."
