#!/bin/bash
# Cuts the close-ups the site shows of parts of Huddle's window out of the screenshots that
# capture.sh takes (site/src/images/<shot>-<appearance>-2x.webp), in light and dark:
# site/src/images/crop-<name>-<appearance>.webp, at Retina resolution.
#
#   site/screenshots/crops.sh
#
# capture.sh runs it after taking the screenshots. A crop is given in the window's points, from its
# top left (the window is 1280 × 820, drawn at 2× from 112, 76 in each screenshot, inside its shadow).
# Needs ImageMagick (magick) and cwebp.
set -euo pipefail
cd "$(dirname "$0")/../.."
IMAGES="site/src/images"
LEFT=112 TOP=76 # where the window starts in a 2× screenshot

#      name          shot    x    y    width height
CROPS="sidebar       main    0    0    340   290
       conversation  main    356  296  640   318
       details       main    356  614  924   160
       thread        thread  904  46   376   560
       search        search  904  46   376   482"

while read -r name shot x y width height; do
  for appearance in light dark; do
    magick "$IMAGES/$shot-$appearance-2x.webp" \
      -crop "$((width * 2))x$((height * 2))+$((LEFT + x * 2))+$((TOP + y * 2))" +repage \
      png:- | cwebp -quiet -q 88 -m 6 -o "$IMAGES/crop-$name-$appearance.webp" -- -
  done
  echo "crop-$name: $((width * 2))×$((height * 2))"
done <<< "$CROPS"
