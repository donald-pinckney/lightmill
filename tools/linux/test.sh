#!/usr/bin/env bash
# Runs LightmillCore's tests on Linux in Docker. Builds the image (tools/linux/Dockerfile)
# when it's missing or the Dockerfile changed; build products live in the
# `lightmill-linux-build` volume between runs.
#
#   tools/linux/test.sh [--clean] [swift test arguments…]
#
# --clean starts from an empty build folder: incremental builds in the volume have gone
# stale after C headers or struct layouts changed, and tests then crash.
set -euo pipefail
cd "$(dirname "$0")/../.."
image=lightmill-linux-test
hash=$(shasum tools/linux/Dockerfile | cut -c1-12)
if [ "$(docker image inspect -f '{{index .Config.Labels "dockerfile"}}' "$image" 2>/dev/null)" != "$hash" ]; then
  docker build -q --label "dockerfile=$hash" -t "$image" tools/linux >/dev/null
fi
clean=0
if [ "${1:-}" = "--clean" ]; then clean=1; shift; fi
docker run --rm -v "$PWD/LightmillCore":/src -v lightmill-linux-build:/build -w /src -e CLEAN=$clean "$image" \
  bash -c 'if [ "$CLEAN" = 1 ]; then rm -rf /build/*-unknown-linux-gnu; fi; swift test --scratch-path /build "$@"' -- "$@"
