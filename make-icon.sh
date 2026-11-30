#!/bin/zsh
# Build the app icon (BrightSync.icns) and the panel logo
# (logo-app.png) from logo-src.png.
# logo-src.png is the transparent SYMBOL (display + sun), with no text.
# Run again only when the logo changes.
set -e
cd "$(dirname "$0")"
SRC="logo-src.png"

# app icon: symbol centered on a transparent square canvas
ICONSRC=$(mktemp -t bsicon)
ICONSRC="$ICONSRC.png"
if command -v magick >/dev/null; then
  magick "$SRC" -background none -gravity center -resize 880x880 -extent 1024x1024 "$ICONSRC"
else
  cp "$SRC" "$ICONSRC"
fi

ISET="BrightSync.iconset"
rm -rf "$ISET"; mkdir "$ISET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICONSRC" --out "$ISET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d "$ICONSRC" --out "$ISET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ISET" -o BrightSync.icns
rm -rf "$ISET" "$ICONSRC"

# panel logo (header): the symbol, already transparent
if command -v magick >/dev/null; then
  magick "$SRC" -resize x120 logo-app.png
else
  sips -z 120 120 "$SRC" --out logo-app.png >/dev/null
fi

echo "created: BrightSync.icns + logo-app.png"
