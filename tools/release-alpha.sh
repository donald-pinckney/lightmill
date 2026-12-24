#!/usr/bin/env bash
# Builds the Mac app and publishes it as a GitHub release, marked latest. Not as a
# prerelease: GitHub leaves prereleases out of the repo page's Releases box and its
# releases/latest link. The version ("0.1.0-alpha.2") and title say it's an alpha, and the
# app's update check goes by the version, so people on full releases aren't offered alphas.
#
#   tools/release-alpha.sh 0.1.0-alpha.1 [--dry-run]
#
# The build is universal (Apple silicon and Intel), Release, and ad-hoc signed with the
# app's entitlements: alphas aren't notarized until there's a Developer ID, so the
# README tells people how to open them. --dry-run builds and zips but doesn't tag or
# publish. GH names the gh to publish with (default: gh).
#
# The release notes come from CHANGELOG.md. Before releasing, open a pull request that
# runs `tools/changelog.py release <version> "<theme>"` (it moves Unreleased under the
# version, with the release's one-line theme, which goes in its title), and release once
# it's merged. Then bring the website up to date with the release.
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:?usage: tools/release-alpha.sh <version> [--dry-run]}"
dry=0; [ "${2:-}" = "--dry-run" ] && dry=1

if [ $dry = 0 ]; then
  [ -z "$(git status --porcelain)" ] || { echo "Commit or stash changes first." >&2; exit 1; }
  [ "$(git rev-parse --abbrev-ref HEAD)" = main ] || { echo "Release from main." >&2; exit 1; }
  notes="$(tools/changelog.py notes "$version")" || {
    echo "Run tools/changelog.py release $version in a pull request first, and merge it." >&2
    exit 1
  }
  theme="$(tools/changelog.py theme "$version")"
fi

# Everything verified first: the checks, the engine's tests and both app builds on this Mac,
# then (for a real release) the engine's tests on Linux and macOS in GitHub's Full tests
# workflow, for the commit being released. Pull requests get only the quick checks.
tools/check.sh --full
if [ $dry = 0 ]; then
  sha="$(git rev-parse HEAD)"
  ${GH:-gh} workflow run tests.yml --ref main
  sleep 10
  run="$(${GH:-gh} run list --workflow tests.yml --branch main --event workflow_dispatch --limit 5 \
         --json databaseId,headSha -q "[.[] | select(.headSha == \"$sha\")][0].databaseId")"
  [ -n "$run" ] || { echo "Couldn't find the Full tests run for $sha." >&2; exit 1; }
  echo "Full tests: run $run"
  ${GH:-gh} run watch "$run" --exit-status --interval 20 >/dev/null || { echo "Full tests failed: run $run." >&2; exit 1; }
fi

out="$(mktemp -d)"
build="$out/build"
xcodegen generate >/dev/null
xcodebuild -project Lightmill.xcodeproj -scheme LightmillMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$build" \
  MARKETING_VERSION="${version%%-*}" CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
  LIGHTMILL_RELEASE="$version" \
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
${GH:-gh} release create "v$version" "$zip" --latest --title "Lightmill $version: $theme" --notes "$(cat <<EOF
$notes

**Install.** For macOS 14 or later, Apple silicon and Intel. This build isn't notarized:
after macOS blocks the first launch, open System Settings → Privacy & Security and click
**Open Anyway** next to Lightmill.
EOF
)"
