#!/usr/bin/env bash
# Builds the Mac app and publishes it as a GitHub pre-release.
#
#   tools/release-alpha.sh 0.1.0-alpha.1 [--dry-run]
#
# The build is universal (Apple silicon and Intel), Release, and ad-hoc signed with the
# app's entitlements: alphas aren't notarized until there's a Developer ID, so the
# README tells people how to open them. --dry-run builds and zips but doesn't tag or
# publish. GH names the gh to publish with (default: gh).
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:?usage: tools/release-alpha.sh <version> [--dry-run]}"
dry=0; [ "${2:-}" = "--dry-run" ] && dry=1

if [ $dry = 0 ]; then
  [ -z "$(git status --porcelain)" ] || { echo "Commit or stash changes first." >&2; exit 1; }
  [ "$(git rev-parse --abbrev-ref HEAD)" = main ] || { echo "Release from main." >&2; exit 1; }
fi

out="$(mktemp -d)"
build="$out/build"
xcodegen generate >/dev/null
xcodebuild -project Lightmill.xcodeproj -scheme LightmillMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$build" \
  MARKETING_VERSION="${version%%-*}" CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
  CODE_SIGNING_ALLOWED=NO build | grep -E "error:|BUILD" || true
app="$build/Build/Products/Release/Lightmill.app"
[ -d "$app" ] || { echo "The build failed." >&2; exit 1; }

# Ad-hoc signature with the sandbox entitlements (every Apple-silicon binary needs a
# signature; an ad-hoc one needs no certificate).
codesign --force --deep --options runtime --sign - --entitlements App/macOS/LightmillMac.entitlements "$app"
codesign --verify --deep --strict "$app"
lipo -archs "$app/Contents/MacOS/Lightmill"

zip="$out/Lightmill-$version-mac.zip"
ditto -c -k --keepParent "$app" "$zip"
echo "Built $zip ($(du -h "$zip" | cut -f1))"

if [ $dry = 1 ]; then exit 0; fi
git tag "v$version"
git push origin "v$version"
${GH:-gh} release create "v$version" "$zip" --prerelease --title "Lightmill $version" --notes "$(cat <<EOF
An alpha build of Lightmill for the Mac (macOS 14 or later, Apple silicon and Intel).

It isn't notarized yet: after the first launch is blocked, open System Settings → Privacy
& Security and click **Open Anyway** next to Lightmill. See the README for what works and
what doesn't.
EOF
)"
