#!/usr/bin/env bash
# Prints the path of the Slang compiler the GPU kernels are built with, downloading it the
# first time: the version in LightmillCore/Sources/LightmillGPU/Kernels/SLANG_VERSION, from
# shader-slang's GitHub releases, checked against its SHA-256 below and kept in the cache.
# Shaders/build.sh and tools/check.sh use it; SLANGC=/path/to/slangc overrides it there.
#
#   tools/slangc.sh          the path (downloads it if needed)
#
# Only the Mac on Apple silicon is pinned (where the kernels are built and checked). On
# other machines, set SLANGC to slangc of the same version.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
version="$(tr -d '[:space:]' < "$root/LightmillCore/Sources/LightmillGPU/Kernels/SLANG_VERSION")"

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) platform=macos-aarch64 ;;
  *) echo "tools/slangc.sh: no pinned slangc for $(uname -s) $(uname -m); set SLANGC to slangc $version" >&2; exit 1 ;;
esac
# SHA-256 of slang-<version>-<platform>.tar.gz, one line per pinned version.
case "$version-$platform" in
  2026.21-macos-aarch64) sha=c3d3c959ba3e0c8fdb6c2a5cf6a471ed097ed19c41820af9fb21625779794fb2 ;;
  *) echo "tools/slangc.sh: no SHA-256 pinned for slang $version ($platform); add it here" >&2; exit 1 ;;
esac

cache="${XDG_CACHE_HOME:-$HOME/Library/Caches}/Lightmill/slang-$version"
if [ ! -x "$cache/bin/slangc" ]; then
  archive="slang-$version-$platform.tar.gz"
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  echo "Downloading $archive" >&2
  curl -fsSL -o "$tmp/$archive" "https://github.com/shader-slang/slang/releases/download/v$version/$archive"
  echo "$sha  $tmp/$archive" | shasum -a 256 -c - >/dev/null || { echo "tools/slangc.sh: $archive doesn't match its SHA-256" >&2; exit 1; }
  mkdir -p "$tmp/x" && tar -xzf "$tmp/$archive" -C "$tmp/x"
  mkdir -p "$(dirname "$cache")" && rm -rf "$cache" && mv "$tmp/x" "$cache"
fi
echo "$cache/bin/slangc"
