#!/usr/bin/env bash
# Retakes the README's screenshots, the same way every time.
#
#   tools/screenshots/take.sh [mac] [iphone]      (both when neither is given)
#
# 1. Downloads the sample raws in samples.json (CC0, from raw.pixls.us) to
#    ~/Pictures/Scenic CC0 Samples, checking each file's SHA-256. The Mac app is
#    sandboxed, and Pictures is a folder it may read.
# 2. Builds the debug apps. In UI-test mode they use a throwaway library of their own,
#    never the real one.
# 3. Runs each scene (App/Shared/Model/ScreenshotScene.swift): the app arranges itself
#    and logs "screenshot scene ready", and this captures it.
#    - Mac: the app's window, which needs Screen Recording permission for the terminal.
#      The window appears on screen for a few seconds per scene.
#    - iPhone: the simulator's screen, with a clean status bar.
# 4. Frames the captures as devices (frame.py) into docs/screenshots/.
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
want_mac=1; want_iphone=1
if [ $# -gt 0 ]; then want_mac=0; want_iphone=0; for a in "$@"; do [ "$a" = mac ] && want_mac=1; [ "$a" = iphone ] && want_iphone=1; done; fi

samples="$HOME/Pictures/Scenic CC0 Samples"
work="${SCENIC_SCREENSHOTS_WORK:-$(mktemp -d)}"
raw="$work/raw"; mkdir -p "$samples" "$raw"
echo "Working in $work"

# 1. Samples.
python3 - "$samples" <<'PY'
import hashlib, json, os, sys, urllib.parse, urllib.request
folder = sys.argv[1]
manifest = json.load(open("tools/screenshots/samples.json"))
for p in manifest["photos"]:
    path = os.path.join(folder, p["name"])
    if os.path.exists(path) and hashlib.sha256(open(path, "rb").read()).hexdigest() == p["sha256"]:
        continue
    print("Downloading", p["name"])
    url = urllib.parse.quote(p["url"], safe=":/")
    data = urllib.request.urlopen(url).read()
    if hashlib.sha256(data).hexdigest() != p["sha256"]:
        sys.exit(f"{p['name']}: checksum mismatch")
    open(path, "wb").write(data)
open(os.path.join(folder, "SOURCE.txt"), "w").write(
    f"Raw photos from {manifest['source']}, {manifest['license']}.\nUsed for Scenic's screenshots (tools/screenshots/take.sh).\n")
PY

xcodegen generate >/dev/null

# Waits until the app (on the Mac, or with `simctl spawn` in front) logs that its scene
# is ready, after `since`.
wait_ready() {
  local since="$1"; shift
  for _ in $(seq 1 120); do
    if "$@" log show --start "$since" --style compact \
         --predicate 'subsystem == "app.scenic" AND eventMessage CONTAINS "screenshot scene ready"' 2>/dev/null \
         | grep -q "screenshot scene ready"; then return 0; fi
    sleep 3
  done
  echo "The scene never became ready." >&2; return 1
}

# 2–3. Mac.
if [ $want_mac = 1 ]; then
  xcodebuild -project Scenic.xcodeproj -scheme ScenicMac -configuration Debug -derivedDataPath "$work/mac" \
    build 2>&1 | grep -E "error:|BUILD" || true
  app="$work/mac/Build/Products/Debug/Scenic.app"
  swiftc -O tools/screenshots/window-id.swift -o "$work/window-id"
  for scene in library develop palette culling; do
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    open -n "$app" --args -ScenicUITest -ScenicUITestPhotos "$samples" -ScenicScene "$scene" -ApplePersistenceIgnoreState YES
    sleep 3
    pid=$(pgrep -nf "$app/Contents/MacOS/Scenic")
    # Launched from a shell, the app starts without a window; reopening it makes one.
    open "$app"
    wait_ready "$since"
    window=$("$work/window-id" "$pid")
    screencapture -l "$window" -o -x "$raw/mac-$scene.png"
    echo "Captured mac-$scene"
    kill "$pid"
    sleep 2
  done
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" || true
fi

# 2–3. iPhone, in the simulator.
if [ $want_iphone = 1 ]; then
  device="${SCENIC_SIMULATOR:-iPhone 18 Pro}"
  udid=$(xcrun simctl list devices available -j | python3 -c "
import json, sys
for runtime, ds in json.load(sys.stdin)['devices'].items():
    for d in ds:
        if d['name'] == '$device': print(d['udid']); raise SystemExit")
  [ -n "$udid" ] || { echo "No simulator named $device." >&2; exit 1; }
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl ui "$udid" appearance dark
  xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
  xcodebuild -project Scenic.xcodeproj -scheme Scenic -configuration Debug -derivedDataPath "$work/ios" \
    -destination "id=$udid" CODE_SIGNING_ALLOWED=NO build 2>&1 | grep -E "error:|BUILD" || true
  xcrun simctl install "$udid" "$work/ios/Build/Products/Debug-iphonesimulator/Scenic.app"
  for scene in library develop culling; do
    extra=()
    [ "$scene" = develop ] && extra=(-ScenicOpenEditor Grade -ScenicFocus Saturation)
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    xcrun simctl launch --terminate-running-process "$udid" app.scenic.editor \
      -ScenicUITest -ScenicUITestPhotos "$samples" -ScenicScene "$scene" "${extra[@]}" >/dev/null
    wait_ready "$since" xcrun simctl spawn "$udid"
    xcrun simctl io "$udid" screenshot "$raw/iphone-$scene.png" >/dev/null
    echo "Captured iphone-$scene"
  done
  xcrun simctl terminate "$udid" app.scenic.editor || true
  xcrun simctl status_bar "$udid" clear || true
fi

# 4. Frames.
python3 tools/screenshots/frame.py "$raw" "$root/docs/screenshots"
echo "Screenshots written to docs/screenshots/."
