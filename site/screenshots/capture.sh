#!/bin/bash
# Takes the website's screenshots from Huddle Dev, signed in as Maya (@mlindqvist, site/screenshots/seed.py), in
# light and dark, and writes them to site/src/images as WebP: <shot>-<appearance>-2x.webp as
# captured on a Retina screen, and -1x at half the size. Also images/og.jpg, the picture shown when
# a link to the site is shared, from the light main shot, and the close-ups crops.sh cuts from them.
#
#   site/screenshots/capture.sh                # main, thread and search
#   site/screenshots/capture.sh thread         # one of them
#
# Needs the local Synapse (dev/synapse/setup.sh) with the seed, a current Dev build
# (Scripts/run-dev.sh, or Scripts/build-app.sh debug), cwebp (brew install webp), and Accessibility
# access for the terminal. Dev opens in the background, behind your windows and clear of the
# pointer (window.swift), and comes forward only for the moment of each shot, so it's drawn as the
# window in use (capture_in_front). Never the release app.
#
# Maya is signed in to Dev the first time and stays signed in, beside the test accounts: that first
# session sets up her cross-signing, so it's verified, and a later one couldn't be (Dev would then
# show "This Mac isn't verified" in the screenshots). Each run empties her caches first, so Dev
# shows the rooms as seeded, after seed.py --reset too.
set -euo pipefail
cd "$(dirname "$0")/../.."

APP="build/Huddle Dev.app"
OUT="site/src/images"
WIDTH=1280 HEIGHT=820
MAYA=mlindqvist
CLEAR="HUDDLE_DEV_CLEAR_CACHES=$MAYA" # the first launch only
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
set -a; source dev/synapse/dev.env; set +a

quit_dev() {
  osascript -e 'tell application id "app.huddle.Huddle.dev" to quit' > /dev/null 2>&1 || true
  for _ in $(seq 1 40); do pgrep -f "Huddle Dev.app/Contents/MacOS/Huddle" > /dev/null || return 0; sleep 0.5; done
  echo "Huddle Dev didn't quit." >&2
  exit 1
}

# Starts Dev in the background with the given HUDDLE_DEV_* settings, and waits for its window.
launch_dev() {
  local args=(-g -n --stdout .build/dev.log --stderr .build/dev.log
    --env "HUDDLE_DEV_SERVER=$HUDDLE_DEV_SERVER" --env "HUDDLE_DEV_PASSWORD=$HUDDLE_DEV_PASSWORD"
    --env HUDDLE_DEV_MUTE_AUDIO=1 --env HUDDLE_DEV_ASSUME_ACTIVE=1)
  local setting
  for setting in "$@"; do args+=(--env "$setting"); done
  quit_dev
  swift site/screenshots/window.swift place "$WIDTH" "$HEIGHT"
  open "${args[@]}" "$APP"
  for _ in $(seq 1 60); do
    PID="$(pgrep -n -f "Huddle Dev.app/Contents/MacOS/Huddle" || true)"
    [ -n "$PID" ] && swift site/screenshots/window.swift "$PID" > /dev/null 2>&1 && return 0
    sleep 0.5
  done
  echo "Huddle Dev's window didn't appear." >&2
  exit 1
}

# Seconds since the keyboard or mouse was last used.
idle() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { printf "%d", $NF / 1000000000; exit }'; }

# Captures Dev's window as macOS draws the window you're using (coloured traffic lights, the
# selection in the accent colour), which it does only for the app in front: Dev comes forward for
# about a second, once the keyboard and mouse have been left alone for a few seconds, and whatever
# was in front goes back. Taken again if you did something meanwhile, which may have gone to Dev.
capture_in_front() {
  local out="$1" window previous attempt start
  for attempt in 1 2 3 4 5; do
    window="$(swift site/screenshots/window.swift "$PID")"
    until [ "$(idle)" -ge 3 ]; do sleep 0.5; done
    start="$(date +%s)"
    previous="$(osascript -e 'tell application "System Events" to get bundle identifier of first application process whose frontmost is true' 2> /dev/null || true)"
    osascript -e 'tell application id "app.huddle.Huddle.dev" to activate'
    sleep 1
    screencapture -x -l "$window" "$out"
    if [ -n "$previous" ] && [ "$previous" != app.huddle.Huddle.dev ]; then
      osascript -e "tell application id \"$previous\" to activate" || true
    fi
    [ "$(idle)" -ge $(($(date +%s) - start)) ] && return 0
    echo "You used the keyboard or mouse while Dev was in front: taking it again." >&2
  done
  echo "Couldn't take the shot with Dev in front undisturbed." >&2
  exit 1
}

shoot() {
  local name="$1"; shift
  local appearance
  for appearance in light dark; do
    launch_dev "HUDDLE_DEV_ACCOUNTS=$MAYA" "HUDDLE_DEV_APPEARANCE=$appearance" ${CLEAR:+"$CLEAR"} "$@"
    CLEAR=""
    sleep 10 # sync, pictures and the layout settling
    capture_in_front "$WORK/$name-$appearance.png"
    local w h
    read -r w h <<< "$(sips -g pixelWidth -g pixelHeight "$WORK/$name-$appearance.png" | awk '/pixel/ {print $2}' | tr '\n' ' ')"
    cwebp -quiet -q 85 -alpha_q 90 -m 6 "$WORK/$name-$appearance.png" -o "$OUT/$name-$appearance-2x.webp"
    cwebp -quiet -q 85 -alpha_q 90 -m 6 -resize $((w / 2)) $((h / 2)) "$WORK/$name-$appearance.png" -o "$OUT/$name-$appearance-1x.webp"
    echo "$name-$appearance: ${w}×${h}"
    if [ "$name-$appearance" = main-light ]; then
      swift site/screenshots/og.swift "$OUT/icon-512.png" "$WORK/main-light.png" "$WORK/og.png"
      sips -s format jpeg -s formatOptions 86 "$WORK/og.png" --out "$OUT/og.jpg" > /dev/null
    fi
  done
}

shots=("${@:-main thread search}")
for shot in ${shots[*]}; do
  case "$shot" in
    main) shoot main "HUDDLE_DEV_SELECT=$MAYA/Launch Planning" ;;
    thread) shoot thread "HUDDLE_DEV_SELECT=$MAYA/Launch Planning" "HUDDLE_DEV_THREAD=Should we move the launch" ;;
    search) shoot search "HUDDLE_DEV_SELECT=$MAYA/Launch Planning" HUDDLE_DEV_SEARCH=launch HUDDLE_DEV_SEARCH_ALL=1 ;;
    *) echo "No shot called $shot." >&2; exit 2 ;;
  esac
done

quit_dev

# The close-ups the pages show of parts of the window, cut from the new screenshots.
site/screenshots/crops.sh
