#!/usr/bin/env bash
# Compiles Kernels.slang into one SPIR-V module (Vulkan) and one Metal source file per
# kernel, under Sources/LightmillGPU/Kernels. The outputs are committed, so building the
# app needs neither slangc nor this script; run it after changing a kernel.
#
#   SLANGC=/path/to/slangc ./Shaders/build.sh
#
# Each kernel is compiled on its own so its buffers are numbered from 0 on both backends.
set -euo pipefail
cd "$(dirname "$0")/.."
SLANGC="${SLANGC:-slangc}"
SRC=Shaders/Kernels.slang
OUT=Sources/LightmillGPU/Kernels
mkdir -p "$OUT"
rm -f "$OUT"/*.spv "$OUT"/*.metal

kernels=$(grep -oE '^KERNEL void [a-z0-9_]+' "$SRC" | awk '{print $3}')
for k in $kernels; do
  "$SLANGC" "$SRC" -entry "$k" -target spirv -o "$OUT/$k.spv"
  "$SLANGC" "$SRC" -entry "$k" -target metal -o "$OUT/$k.metal"
done
"$SLANGC" -version > "$OUT/SLANG_VERSION" 2>&1   # slangc prints its version on stderr
echo "compiled: $(echo $kernels | tr '\n' ' ')"
