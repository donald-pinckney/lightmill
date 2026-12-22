#!/usr/bin/env bash
# Opens the debug Mac app in Develop on one photo, at one page or tool, to look at a screen
# without clicking through to it. It builds the app first if anything has changed.
#
#   tools/show.sh <photo> [page or tool] [options]
#
#   <photo>            a raw, JPEG, HEIC… in ~/Pictures (the app is sandboxed, and that's
#                      the folder it may read)
#   page               Edited, Light (when none is given), Tone, Color, Grade, Detail or
#                      Geometry, which shows the crop's frame
#   tool               a control or its module, by a name the app's search knows: Saturation,
#                      "blue sat", "Tone Equalizer". It's the active one, on its page.
#   --before           show the photo before its edit
#   --zoom <percent>   zoom into its middle: at 100, a pixel of the photo is a pixel of the
#                      screen. Never less than the whole photo, or more than 8 times that.
#   --search <text>    open the search, with this typed in it
#   --save <file.png>  save a picture of the window and quit, instead of leaving it open.
#                      Needs Screen Recording permission for the terminal, and the window
#                      comes to the front for it.
#
#   tools/show.sh ~/Pictures/"Lightmill CC0 Samples/Nikon D5300.NEF" Geometry
#   tools/show.sh ~/Pictures/"Lightmill CC0 Samples/Nikon D5300.NEF" Detail --zoom 100 --save detail.png
#
# The app runs with a throwaway library and settings, never the real ones. They're emptied
# at each launch, so the photo always starts unedited, and a window left open by an earlier
# run is closed. The build is kept in .build/show (delete it to get the space back).
set -euo pipefail
fail() { echo "$1" >&2; exit 1; }
help() { awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; }

photo=""; place=""; save=""
options=()
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) help; exit 0 ;;
    --before) options+=(-LightmillBefore); shift ;;
    --zoom|--search|--save)
      [ $# -ge 2 ] || fail "$1 needs a value. See tools/show.sh --help."
      case "$1" in
        --zoom)
          zoom="${2%\%}"
          [[ "$zoom" =~ ^[1-9][0-9]*$ ]] || fail "--zoom takes a percentage, such as 100, not \"$2\"."
          options+=(-LightmillZoom "$zoom") ;;
        --search) options+=(-LightmillCommand "$2") ;;
        --save) save="$2" ;;
      esac
      shift 2 ;;
    -*) fail "There's no option $1. See tools/show.sh --help." ;;
    *)
      if [ -z "$photo" ]; then photo="$1"; elif [ -z "$place" ]; then place="$1"
      else fail "\"$1\" is one too many: a photo, then a page or a tool (in quotes if it's several words)."; fi
      shift ;;
  esac
done

[ -n "$photo" ] || { help >&2; exit 1; }
[ -f "$photo" ] || fail "There's no photo at $photo."
photo="$(realpath "$photo")"
case "$photo" in
  "$HOME/Pictures/"*) ;;
  *) fail "Lightmill is sandboxed and can only read photos in ~/Pictures. Copy this one there first: $photo" ;;
esac
if [ -n "$save" ]; then
  case "$save" in *.png) ;; *) fail "--save makes a PNG: give it a name that ends in .png, not \"$save\"." ;; esac
  [ -d "$(dirname "$save")" ] || fail "There's no folder $(dirname "$save") to save in."
  save="$(realpath "$(dirname "$save")")/$(basename "$save")"
fi

case "$(printf '%s' "$place" | tr '[:upper:]' '[:lower:]')" in
  ""|light) page=Light ;;
  edited) page=Edited ;;
  tone) page=Tone ;;
  color) page=Color ;;
  grade) page=Grade ;;
  detail) page=Detail ;;
  geometry|crop) page=Geometry ;;
  *) page=Light; options+=(-LightmillFocus "$place") ;;   # which goes to its own page
esac
[ $page != Geometry ] || [ -z "${zoom:-}" ] || fail "Geometry always shows the whole photo, so --zoom does nothing there."

cd "$(dirname "$0")/.."
. tools/mac-app.sh
[ -z "$save" ] || check_unlocked

build="$PWD/.build/show"
app="$build/Build/Products/Debug/Lightmill.app"
if ! mac_is_built "$build"; then
  echo "Building the debug app (a few minutes the first time)…"
  build_mac "$build"
fi

name="$(basename "$photo")"
launch_mac "$app" -LightmillUITest -LightmillUITestPhotos "$photo" -ApplePersistenceIgnoreState YES \
  -LightmillOpen "${name%.*}" -LightmillOpenEditor "$page" ${options[@]+"${options[@]}"}
trap 'kill "$pid" 2>/dev/null || true; forget_mac "$app"' EXIT
wait_ready "$since"

# What went wrong on the way (a photo it can't develop, a tool with another name).
errors="$(log show --start "$since" --style compact \
  --predicate "subsystem == \"app.lightmill\" AND logType == \"error\" AND processIdentifier == $pid" 2>/dev/null \
  | sed -n 's/^.*\[app\.lightmill:[a-z]*\] //p')"
[ -z "$errors" ] || echo "$errors" >&2
case "$errors" in *-Lightmill*) exit 1 ;; esac

if [ -n "$save" ]; then
  capture_mac "$app" "$build" "$save"
  echo "Saved $save"
else
  trap - EXIT
  forget_mac "$app"
  echo "Lightmill is open on $name. Quit it when you're done, or run this again for another."
fi
