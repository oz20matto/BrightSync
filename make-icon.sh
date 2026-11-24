#!/bin/zsh
# Genera l'icona dell'app (BrightSync.icns) e il logo per il pannello
# (logo-app.png) a partire da logo-src.png.
# logo-src.png è il SIMBOLO (monitor+sole) trasparente, senza testo.
# Da rilanciare solo se cambia il logo.
set -e
cd "$(dirname "$0")"
SRC="logo-src.png"

# icona app: simbolo centrato su un canvas quadrato trasparente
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

# logo per il pannello (header): il simbolo, già trasparente
if command -v magick >/dev/null; then
  magick "$SRC" -resize x120 logo-app.png
else
  sips -z 120 120 "$SRC" --out logo-app.png >/dev/null
fi

echo "creati: BrightSync.icns + logo-app.png"
