# The debug Mac app, for the scripts that open it and take pictures of its window. Sourced
# by tools/show.sh and tools/screenshots/take.sh, from the repository's root.
#
# They launch it in UI-test mode (App/Shared/Model/DebugLaunch.swift), where it uses a
# throwaway library and settings of its own, never the real ones.

# Fails if the screen is locked, which draws every window as inactive (grey traffic lights
# and selections).
check_unlocked() {
  if ioreg -n Root -d1 -a | plutil -extract IOConsoleUsers.0.CGSSessionScreenIsLocked raw -o - - 2>/dev/null | grep -q true; then
    echo "The screen is locked: unlock the Mac, then run this again." >&2; return 1
  fi
}

# build_mac <folder>: builds the app into <folder>/Build/Products/Debug/Lightmill.app, and
# the tool that finds its window.
build_mac() {
  mkdir -p "$1"
  xcodegen generate >/dev/null
  # What's changed after this is newer than the build.
  touch "$1/started"
  if ! xcodebuild -project Lightmill.xcodeproj -scheme LightmillMac -configuration Debug -destination 'platform=macOS' \
       -derivedDataPath "$1" build >"$1/build.log" 2>&1; then
    grep "error:" "$1/build.log" | sort -u | head -20 >&2
    echo "The Mac app didn't build (full log: $1/build.log)." >&2; return 1
  fi
  swiftc -O tools/screenshots/window-id.swift -o "$1/window-id"
  mv "$1/started" "$1/built"
}

# mac_is_built <folder>: whether nothing the app is built from has changed since.
mac_is_built() {
  [ -e "$1/built" ] && [ -z "$(find App LightmillCore/Sources LightmillCore/Package.swift Config project.yml \
    tools/screenshots/window-id.swift -newer "$1/built" -print -quit)" ]
}

# launch_mac <app> <arguments>: opens it, and sets $pid and $since (when that was).
launch_mac() {
  local app="$1"; shift
  # One at a time: they share the throwaway library, which each launch empties.
  if pkill -f '/Lightmill\.app/Contents/MacOS/Lightmill .*-LightmillUITest'; then sleep 2; fi
  since="$(date '+%Y-%m-%d %H:%M:%S')"
  open -n "$app" --args "$@"
  sleep 3
  pid=$(pgrep -nf "$app/Contents/MacOS/Lightmill") || { echo "Lightmill didn't start." >&2; return 1; }
  # Launched from a shell, the app starts without a window; reopening it makes one.
  open "$app"
}

# wait_ready <since> [command]: waits until the app (on the Mac, where $pid is its process,
# or with `simctl spawn` as the command) logs that its scene is ready.
wait_ready() {
  local since="$1"; shift
  for _ in $(seq 1 120); do
    if "$@" log show --start "$since" --style compact \
         --predicate 'subsystem == "app.lightmill" AND eventMessage CONTAINS "launch arguments applied"' 2>/dev/null \
         | grep -q "launch arguments applied"; then return 0; fi
    if [ -n "${pid:-}" ] && ! kill -0 "$pid" 2>/dev/null; then
      echo "Lightmill quit before its scene was ready." >&2; return 1
    fi
    sleep 3
  done
  echo "The scene never became ready." >&2; return 1
}

# capture_mac <app> <folder it was built in> <png>: a picture of the window of $pid. Needs
# Screen Recording permission for the terminal.
capture_mac() {
  local window
  # Bring it in front, so its window is the active one, and check that it is.
  open "$1"; sleep 1
  if ! lsappinfo info -only bundleid "$(lsappinfo front)" | grep -q app.lightmill.editor; then
    echo "Lightmill isn't the active app, so its window would look inactive." >&2; return 1
  fi
  window=$("$2/window-id" "$pid")
  [ -n "$window" ] || { echo "Lightmill has no window on screen." >&2; return 1; }
  screencapture -l "$window" -o -x "$3"
}

# forget_mac <app>: so nothing else (a double-click, a link) opens this copy.
forget_mac() {
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$1" >/dev/null 2>&1 || true
}
