#!/usr/bin/env bash
# Regenerates every platform icon from branding/logo.svg, keeping each file's existing pixel size.
set -euo pipefail
cd "$(dirname "$0")/.."
SVG=branding/logo.svg
render() { magick -background white -density 300 "$SVG" -resize "${2}x${2}" -alpha remove -alpha off "$1"; }
# maskable: artwork at 70% on a white canvas so launcher masks never clip it
maskable() { magick -background white -density 300 "$SVG" -resize "$(( $2 * 70 / 100 ))x$(( $2 * 70 / 100 ))" -gravity center -extent "${2}x${2}" -alpha remove -alpha off "$1"; }
# macOS: inset rounded tile with transparent corners
macos() { local s=$2 in=$(( $2 * 82 / 100 )) tmp; tmp=$(mktemp --suffix=.png)
  render "$tmp" "$in"
  python3 - "$tmp" "$1" "$s" "$in" <<'PY'
import sys
from PIL import Image, ImageDraw
src, dst, s, n = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
tile = Image.open(src).convert('RGBA')
mask = Image.new('L', (n * 4, n * 4), 0)
ImageDraw.Draw(mask).rounded_rectangle((0, 0, n * 4 - 1, n * 4 - 1), n * 4 * 22 // 100, fill=255)
tile.putalpha(mask.resize((n, n), Image.LANCZOS))
out = Image.new('RGBA', (s, s), (0, 0, 0, 0)); out.paste(tile, ((s - n) // 2, (s - n) // 2), tile); out.save(dst)
PY
  rm -f "$tmp"; }

size() { magick identify -format '%w' "$1"; }
for f in android/app/src/main/res/mipmap-*/ic_launcher.png ios/Runner/Assets.xcassets/AppIcon.appiconset/*.png \
         linux/icons/*.png web/favicon.png web/icons/Icon-192.png web/icons/Icon-512.png; do render "$f" "$(size "$f")"; done
for f in web/icons/Icon-maskable-*.png; do maskable "$f" "$(size "$f")"; done
for f in macos/Runner/Assets.xcassets/AppIcon.appiconset/*.png; do macos "$f" "$(size "$f")"; done
magick -background white -density 300 "$SVG" -alpha remove -define icon:auto-resize=256,128,64,48,32,16 windows/runner/resources/app_icon.ico
