#!/usr/bin/env bash
# The open-source build is local-only (DECISIONS.md, "Data and sync"): nothing leaves the
# device except the lens-profile download from lensfun's site. This fails if any other
# Swift source makes a network request or links a cloud SDK, so a change that would
# quietly add one is caught in CI.
set -euo pipefail
cd "$(dirname "$0")/.."
allowed='ScenicCore/Sources/ScenicCore/Lens/LensProfileUpdater.swift'
hits=$(grep -rlE 'URLSession|NWConnection|URLSessionWebSocketTask|import (Supabase|Network|FirebaseCore|Alamofire)' \
          --include='*.swift' App ScenicCore/Sources | grep -vx "$allowed" || true)
if [ -n "$hits" ]; then
  echo "Network use outside the lens-profile download:" >&2
  echo "$hits" >&2
  exit 1
fi
echo "Local-only: no network use outside $allowed."
