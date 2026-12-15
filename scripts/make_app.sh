#!/bin/bash
# Builds "Photo Sorter.app" from the Swift package. Runs on a Mac (the GitHub macOS runner does this).
# usage: scripts/make_app.sh <output folder>
set -euo pipefail
OUT="${1:-app-output}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
cd "$HERE"

echo "== building (universal: Apple Silicon + Intel)"
swift build -c release --product PhotoSorter --arch arm64 --arch x86_64
BIN="$(swift build -c release --product PhotoSorter --arch arm64 --arch x86_64 --show-bin-path)/PhotoSorter"

APP="$OUT/Photo Sorter.app"
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PhotoSorter"
cp scripts/Info.plist "$APP/Contents/Info.plist"

echo "== icon"
if python3 -c "import PIL" 2>/dev/null || python3 -m pip install --quiet pillow; then
  python3 scripts/make_icon.py "$OUT/icon-1024.png"
  ICONSET="$OUT/AppIcon.iconset"; mkdir -p "$ICONSET"
  for s in 16 32 64 128 256 512; do
    sips -z $s $s "$OUT/icon-1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s*2)); sips -z $d $d "$OUT/icon-1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns" || echo "icon step failed (app still works)"
  rm -rf "$ICONSET" "$OUT/icon-1024.png"
fi

echo "== ad-hoc sign (no developer account needed; macOS will still say 'unidentified developer')"
xattr -cr "$APP"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP" && echo "signature ok"
lipo -info "$APP/Contents/MacOS/PhotoSorter"
echo "== done: $APP"
