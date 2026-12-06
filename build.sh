#!/bin/zsh
# Compile BrightSync and build the BrightSync.app bundle (menu-bar only).
# NB: the bundle identifier stays com.local.brightsync ON PURPOSE, so the
# Accessibility permission and saved settings stay valid after the rename.
set -e
cd "$(dirname "$0")"

APP="BrightSync.app"
MACOS="$APP/Contents/MacOS"
RES="$APP/Contents/Resources"

mkdir -p "$MACOS" "$RES"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>            <string>BrightSync</string>
  <key>CFBundleDisplayName</key>     <string>BrightSync</string>
  <key>CFBundleIdentifier</key>      <string>com.local.brightsync</string>
  <key>CFBundleVersion</key>         <string>0.3</string>
  <key>CFBundleShortVersionString</key><string>0.3</string>
  <key>CFBundleExecutable</key>      <string>BrightSync</string>
  <key>CFBundleIconFile</key>        <string>BrightSync</string>
  <key>CFBundlePackageType</key>     <string>APPL</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>LSMinimumSystemVersion</key>  <string>12.0</string>
  <key>LSUIElement</key>             <true/>
  <key>NSPrincipalClass</key>        <string>NSApplication</string>
  <key>NSAppleEventsUsageDescription</key><string>BrightSync uses system events only to switch the macOS light and dark appearance.</string>
  <key>NSLocationUsageDescription</key><string>BrightSync uses your location only to calculate sunrise and sunset for automatic warmth. It stays on the device and never goes over the network.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>BrightSync uses your location only to calculate sunrise and sunset for automatic warmth. It stays on the device and never goes over the network.</string>
  <key>NSHumanReadableCopyright</key><string>Ozon LLP · ozonllp.com</string>
</dict>
</plist>
PLIST

# -mmacosx-version-min=12.0: the binary's minos must match the plist
# LSMinimumSystemVersion, or dyld rejects the app on macOS versions older
# than the one it was built on (even when the code would run). Without it, the
# @available(macOS 13.0,*) guards would be dead code.
clang -fobjc-arc -O2 -mmacosx-version-min=12.0 -framework Cocoa -framework CoreGraphics -framework ApplicationServices -framework Carbon -framework IOKit -framework ServiceManagement -framework CoreLocation -framework QuartzCore \
  -o "$MACOS/BrightSync" \
  main.m BSAppDelegate.m BSEngine.m BSGammaBackend.m BSDDCBackend.m BSMonitorProfile.m BSEventTap.m BSSolar.m

# resources: app icon (.icns) + menu-bar logo
# Both are build artifacts (not in git): generate them from logo-src.png when missing,
# otherwise a fresh clone builds an app with no icon and no panel logo.
if [ ! -f BrightSync.icns ] || [ ! -f logo-app.png ]; then ./make-icon.sh; fi
[ -f BrightSync.icns ] && cp BrightSync.icns "$RES/BrightSync.icns"
[ -f logo-app.png ]   && cp logo-app.png   "$RES/logo-app.png"

# built-in monitor profiles (auto-DDC and other per-model tuning)
if [ -d Profiles ]; then
  mkdir -p "$RES/Profiles"
  cp Profiles/*.json "$RES/Profiles/" 2>/dev/null || true
fi

# localized strings (English is the base language; Italian overrides)
if [ -d Localization ]; then
  for lp in Localization/*.lproj; do
    dest="$RES/$(basename "$lp")"
    mkdir -p "$dest"
    cp "$lp"/*.strings "$dest/" 2>/dev/null || true
  done
fi

# signature: stable certificate (permission persists across builds), otherwise ad-hoc
IDENTITY="BrightSync Self-Signed"
if security find-identity 2>/dev/null | grep -q "$IDENTITY"; then
  codesign --force --sign "$IDENTITY" "$APP" >/dev/null 2>&1 && echo "signed with \"$IDENTITY\""
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
  echo "ad-hoc signature (stable cert missing: run ./make-cert.sh)"
fi

echo "OK -> $APP"

# If the app is already installed in /Applications (the stable path for the
# Accessibility permission), update that copy too. Do not force an install:
# copy only when it is already there. NB: quit the running instance BEFORE
# replacing the bundle (removing a live executable would kill it), then relaunch,
# so the app is always the build that just finished.
if [ -d "/Applications/BrightSync.app" ]; then
  WAS_RUNNING=$(pgrep -x BrightSync >/dev/null && echo yes || echo no)
  # pkill exits 1 when no process exists (app not running): ignore only that
  pkill -x BrightSync 2>/dev/null || { rc=$?; [ "$rc" -eq 1 ] || exit "$rc"; }; sleep 0.4
  # IN-PLACE update (rsync), no rm: deleting the bundle would make macOS
  # purge the Accessibility permission already granted. This way it stays.
  rsync -a --delete "$APP/" "/Applications/BrightSync.app/" \
    && echo "updated /Applications/BrightSync.app (in place)"
  if [ "$WAS_RUNNING" = "yes" ]; then open "/Applications/BrightSync.app"; echo "relaunched"; fi
fi
