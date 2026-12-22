#!/usr/bin/env bash
# Saves a small library written by a released version, for the tests that check libraries
# from past versions still open (LightmillCore/Tests/LightmillCoreTests/SavedLibraryTests).
# Run it once after releasing a version whose LightmillStore.schemaVersion is new, then add
# the library to SavedLibraryTests:
#
#   tools/save-library.sh v0.1.0-alpha.3
#
# It builds the tag's own code in a temporary worktree, with only
# SavedLibraryWriter.swift added to its tests, and removes the worktree afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:?usage: tools/save-library.sh <tag>}"
tests=LightmillCore/Tests/LightmillCoreTests
library="$PWD/$tests/Fixtures/Libraries/${tag#v}.db"
[ ! -e "$library" ] || { echo "$library exists; a saved library is never written again." >&2; exit 1; }
work="$(mktemp -d "${TMPDIR:-/tmp}/lightmill-save-library.XXXXXX")"
trap 'git worktree remove --force "$work/tag" 2>/dev/null || true; rm -rf "$work"' EXIT
git worktree add --detach "$work/tag" "$tag" >/dev/null
cp "$tests/SavedLibraryWriter.swift" "$work/tag/$tests/"
(cd "$work/tag/LightmillCore" && LIGHTMILL_SAVE_LIBRARY="$work/library.db" swift test -j 3 --filter SavedLibraryWriter >"$work/log" 2>&1) ||
  { grep -E "error:" "$work/log" | cut -c1-300 | head -20 >&2; exit 1; }
mkdir -p "$(dirname "$library")"
cp "$work/library.db" "$library"
echo "Saved $library"
