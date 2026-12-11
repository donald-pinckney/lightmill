#!/usr/bin/env bash
# Retakes the README's screenshots, the same way every time.
#
#   tools/screenshots/take.sh [mac] [iphone]      (both when neither is given)
#
# 1. Downloads the sample raws in samples.json (CC0, from raw.pixls.us) to
#    ~/Pictures/Lightmill CC0 Samples, checking each file's SHA-256. The Mac app is
#    sandboxed, and Pictures is a folder it may read.
# 2. Builds the debug apps. In UI-test mode they use a throwaway library of their own,
#    never the real one.
# 3. Launches the app once per scene, with debug launch arguments that arrange the
#    library and open the screen (App/Shared/Model/DebugLaunch.swift). When the app logs
#    "launch arguments applied", this captures it.
#    - Mac: the app's window, which needs Screen Recording permission for the terminal.
#      The window appears on screen for a few seconds per scene.
#    - iPhone: the simulator's screen, with a clean status bar.
# 4. Frames the captures as devices (frame.py) into docs/screenshots/.
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
want_mac=1; want_iphone=1
if [ $# -gt 0 ]; then want_mac=0; want_iphone=0; for a in "$@"; do [ "$a" = mac ] && want_mac=1; [ "$a" = iphone ] && want_iphone=1; done; fi

samples="$HOME/Pictures/Lightmill CC0 Samples"
work="${LIGHTMILL_SCREENSHOTS_WORK:-$(mktemp -d)}"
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
    f"Raw photos from {manifest['source']}, {manifest['license']}.\nUsed for Lightmill's screenshots (tools/screenshots/take.sh).\n")
PY

xcodegen generate >/dev/null

# The scenes. Every one starts the same: the samples in an album (in an order that reads
# well as a grid), the harbour photo's saturation nudged up and selected, and the first
# three photos culled.
base=(-LightmillUITest -LightmillUITestPhotos "$samples" -ApplePersistenceIgnoreState YES
      -LightmillAlbum "Sample Raws" -LightmillOpen "Canon EOS M200"
      -LightmillAlbumOrder "Canon EOS R100, Canon EOS R10, Sony ILCE-1M2, Sony DSC-RX100M7A, Sony ILCE-6400A, Panasonic DC-G100D, Sony ZV-E10M2, Nikon D5300, Sony ZV-1M2, Canon EOS M200, Fujifilm X-E5, OM System OM-5 Mark II, Fujifilm X-T30 III, Nikon D2X, Panasonic DC-FZ83"
      -LightmillEdit "Canon EOS M200: colorbalancergb.saturation=0.2")
scene_args() {
  case "$1" in
    library) echo '-LightmillCull|4,keep,reject,done' ;;
    develop) echo '-LightmillCull|4,keep,reject,done|-LightmillOpenEditor|Grade|-LightmillFocus|Saturation' ;;
    palette) echo '-LightmillCull|4,keep,reject,done|-LightmillOpenEditor|Grade|-LightmillCommand|sat' ;;
    culling) echo '-LightmillCull|4,keep,reject' ;;
  esac
}

# Waits until the app (on the Mac, or with `simctl spawn` in front) logs that its scene
# is ready, after `since`.
wait_ready() {
  local since="$1"; shift
  for _ in $(seq 1 120); do
    if "$@" log show --start "$since" --style compact \
         --predicate 'subsystem == "app.lightmill" AND eventMessage CONTAINS "launch arguments applied"' 2>/dev/null \
         | grep -q "launch arguments applied"; then return 0; fi
    sleep 3
  done
  echo "The scene never became ready." >&2; return 1
}

# 2–3. Mac.
if [ $want_mac = 1 ]; then
  # A locked screen draws every window as inactive (grey traffic lights and selections).
  if ioreg -n Root -d1 -a | plutil -extract IOConsoleUsers.0.CGSSessionScreenIsLocked raw -o - - 2>/dev/null | grep -q true; then
    echo "The screen is locked: unlock the Mac, then run this again." >&2; exit 1
  fi
  xcodebuild -project Lightmill.xcodeproj -scheme LightmillMac -configuration Debug -derivedDataPath "$work/mac" \
    build 2>&1 | grep -E "error:|BUILD" || true
  app="$work/mac/Build/Products/Debug/Lightmill.app"
  swiftc -O tools/screenshots/window-id.swift -o "$work/window-id"
  for scene in library develop palette culling; do
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    IFS='|' read -r -a extra <<< "$(scene_args "$scene")"
    open -n "$app" --args "${base[@]}" "${extra[@]}"
    sleep 3
    pid=$(pgrep -nf "$app/Contents/MacOS/Lightmill")
    # Launched from a shell, the app starts without a window; reopening it makes one.
    open "$app"
    wait_ready "$since"
    # Bring it in front, so its window is the active one, and check that it is.
    open "$app"; sleep 1
    if ! lsappinfo info -only bundleid "$(lsappinfo front)" | grep -q app.lightmill.editor; then
      echo "Lightmill isn't the active app, so its window would look inactive." >&2; kill "$pid"; exit 1
    fi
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
  device="${LIGHTMILL_SIMULATOR:-iPhone 18 Pro}"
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
  xcodebuild -project Lightmill.xcodeproj -scheme Lightmill -configuration Debug -derivedDataPath "$work/ios" \
    -destination "id=$udid" CODE_SIGNING_ALLOWED=NO build 2>&1 | grep -E "error:|BUILD" || true
  xcrun simctl install "$udid" "$work/ios/Build/Products/Debug-iphonesimulator/Lightmill.app"
  for scene in library develop culling; do
    IFS='|' read -r -a extra <<< "$(scene_args "$scene")"
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    xcrun simctl launch --terminate-running-process "$udid" app.lightmill.editor "${base[@]}" "${extra[@]}" >/dev/null
    wait_ready "$since" xcrun simctl spawn "$udid"
    xcrun simctl io "$udid" screenshot "$raw/iphone-$scene.png" >/dev/null
    echo "Captured iphone-$scene"
  done
  xcrun simctl terminate "$udid" app.lightmill.editor || true
  xcrun simctl status_bar "$udid" clear || true
fi

# 4. Frames.
python3 tools/screenshots/frame.py "$raw" "$root/docs/screenshots"
echo "Screenshots written to docs/screenshots/."
