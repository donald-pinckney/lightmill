#!/usr/bin/env bash
# Runs LightmillCore's tests on Linux in Docker. Builds the image (tools/linux/Dockerfile)
# when it's missing or the Dockerfile changed; build products live in the
# `lightmill-linux-build` volume between runs.
#
#   tools/linux/test.sh [--clean] [swift test arguments…]
#
# The build starts over when a C header changed since the last run (on any branch: they
# share the volume), as SwiftPM doesn't rebuild the Swift code that uses it and the tests
# then crash. --clean starts it over anyway.
set -euo pipefail
cd "$(dirname "$0")/../.."
image=lightmill-linux-test
hash=$(shasum tools/linux/Dockerfile | cut -c1-12)
if [ "$(docker image inspect -f '{{index .Config.Labels "dockerfile"}}' "$image" 2>/dev/null)" != "$hash" ]; then
  docker build -q --label "dockerfile=$hash" -t "$image" tools/linux >/dev/null
fi
clean=0
if [ "${1:-}" = "--clean" ]; then clean=1; shift; fi
headers=$(find LightmillCore/Sources -type f \( -name '*.h' -o -name '*.hpp' -o -name 'module.modulemap' \) -print0 \
  | LC_ALL=C sort -z | xargs -0 shasum | shasum | cut -c1-12)
docker run --rm -v "$PWD/LightmillCore":/src -v lightmill-linux-build:/build -w /src \
  -e CLEAN=$clean -e HEADERS="$headers" "$image" bash -c '
    if [ "$CLEAN" = 1 ] || [ "$(cat /build/headers 2>/dev/null)" != "$HEADERS" ]; then
      echo "Building from scratch."
      rm -rf /build/*-unknown-linux-gnu; echo "$HEADERS" >/build/headers
    fi
    swift test --scratch-path /build "$@"' -- "$@"
