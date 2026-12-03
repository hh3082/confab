#!/bin/zsh
# Render AppIcon.svg to AppIcon.icns (needs node, rsvg-convert, iconutil).
set -euo pipefail
cd "$(dirname "$0")"
node make_icon.js > AppIcon.svg
SET=$(mktemp -d)/AppIcon.iconset; mkdir -p "$SET"
for n in 16 32 128 256 512; do
  rsvg-convert -w $n AppIcon.svg -o "$SET/icon_${n}x${n}.png"
  rsvg-convert -w $((n*2)) AppIcon.svg -o "$SET/icon_${n}x${n}@2x.png"
done
iconutil -c icns "$SET" -o AppIcon.icns
rm -rf "$(dirname "$SET")"
echo "Wrote $(pwd)/AppIcon.icns"
