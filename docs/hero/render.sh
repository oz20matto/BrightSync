#!/bin/zsh
# Renders docs/hero.png from the real popover code with fake demo data.
# Needs the Command Line Tools; ImageMagick (optional) strips PNG metadata.
set -e
cd "$(dirname "$0")/../.."
OUT="docs/hero.png"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
# the popover header loads logo-app.png next to the executable
if command -v magick >/dev/null; then magick logo-src.png -resize x120 "$TMP/logo-app.png"
else sips -z 120 120 logo-src.png --out "$TMP/logo-app.png" >/dev/null; fi
clang -fobjc-arc -O2 -I. -framework Cocoa -framework ServiceManagement -framework QuartzCore \
  -o "$TMP/render-hero" docs/hero/render-hero.m BSAppDelegate.m
# fixed appearance for the dark-mode switch (instead of the host's setting)
"$TMP/render-hero" "$OUT" -AppleInterfaceStyle Dark
command -v magick >/dev/null && magick "$OUT" -strip "$OUT"
echo "OK -> $OUT"
