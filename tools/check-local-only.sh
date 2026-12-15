#!/usr/bin/env bash
# The open-source build is local-only: nothing leaves the device except the lens-profile
# download from lensfun's site and the Mac app's daily question to GitHub about a newer
# release (no account, nothing about the person or their photos). This fails if any other
# Swift source makes a network request or links a cloud SDK, so a change that would
# quietly add one is caught in CI.
set -euo pipefail
cd "$(dirname "$0")/.."
allowed='LightmillCore/Sources/LightmillCore/Lens/LensProfileUpdater.swift
LightmillCore/Sources/LightmillCore/Update/UpdateCheck.swift'
hits=$(grep -rlE 'URLSession|NWConnection|URLSessionWebSocketTask|import (Supabase|Network|FirebaseCore|Alamofire)' \
          --include='*.swift' App LightmillCore/Sources | grep -vxF "$allowed" || true)
if [ -n "$hits" ]; then
  echo "Network use outside the lens-profile download and the update check:" >&2
  echo "$hits" >&2
  exit 1
fi
echo "Local-only: no network use outside $(echo "$allowed" | tr '\n' ' ')"
