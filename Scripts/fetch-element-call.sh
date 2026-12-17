#!/bin/bash
# Fetches Element Call, the call screen (a web app Huddle runs in a web view, as Element X does),
# at a pinned version into Vendor/ElementCall, for build-app.sh to bundle. It comes from Element's
# Swift package of its embedded build; the source maps are left out (about half its size).
# Element Call is licensed under the AGPL-3.0 (or Element's commercial licence): its licence goes in
# the app's Licenses folder, with where its source is.
set -euo pipefail
cd "$(dirname "$0")/.."

# Bump both to update Element Call: a tag of github.com/element-hq/element-call-swift, and the
# commit it names (git ls-remote <repo> 'refs/tags/<tag>^{}'). The commit is what's checked: a tag
# can be moved to other code, and what's fetched here runs in the app with the microphone.
VERSION="0.28.2"
COMMIT="abb0619fa3260262c72b8c8a2949e525632d43b1"
OUT="Vendor/ElementCall"

if [ -f "$OUT/VERSION" ] && [ "$(cat "$OUT/VERSION")" = "$VERSION" ]; then exit 0; fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
git -c advice.detachedHead=false clone -q --depth 1 --branch "$VERSION" https://github.com/element-hq/element-call-swift "$TMP/source"
if [ "$(git -C "$TMP/source" rev-parse HEAD)" != "$COMMIT" ]; then
  echo "error: Element Call's tag $VERSION isn't commit $COMMIT any more: not bundling it." >&2
  exit 1
fi
rm -rf "$OUT"
mkdir -p "$OUT"
# Exclude source maps, webcam background-blur MediaPipe WASM/TFLite (Huddle is voice-only),
# legacy .woff fonts (macOS 14+ uses .woff2), and unused .ogg soundboard files (~13 MB saved).
rsync -a --exclude '*.map' --exclude 'vision_wasm_internal*' --exclude 'selfie_segmenter*' \
  --exclude '*.woff' --exclude '*.ogg' "$TMP/source/Sources/dist/" "$OUT/dist/"
{
  echo "Element Call $VERSION, the call screen, bundled from https://github.com/element-hq/element-call-swift"
  echo "Its source: https://github.com/element-hq/element-call/tree/v$VERSION"
  echo
  cat "$TMP/source/LICENSE-AGPL-3.0"
} > "$OUT/LICENSE.txt"
echo "$VERSION" > "$OUT/VERSION"
echo "Fetched Element Call $VERSION into $OUT"
