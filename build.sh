#!/bin/zsh
# Compila BrightSync.m e crea il bundle BrightSync.app (menu-bar only).
# NB: il bundle identifier resta com.local.brightsync DI PROPOSITO: così il
# permesso Accessibilità e le impostazioni salvate restano validi dopo il rename.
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
  <key>LSMinimumSystemVersion</key>  <string>12.0</string>
  <key>LSUIElement</key>             <true/>
  <key>NSPrincipalClass</key>        <string>NSApplication</string>
  <key>NSAppleEventsUsageDescription</key><string>BrightSync usa gli eventi di sistema solo per alternare il tema chiaro/scuro di macOS.</string>
  <key>NSLocationUsageDescription</key><string>BrightSync usa la posizione solo per calcolare l'ora di alba e tramonto per il tono caldo automatico. Resta sul dispositivo, niente rete.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>BrightSync usa la posizione solo per calcolare l'ora di alba e tramonto per il tono caldo automatico. Resta sul dispositivo, niente rete.</string>
  <key>NSHumanReadableCopyright</key><string>Ozon LLP · ozonllp.com</string>
</dict>
</plist>
PLIST

# -mmacosx-version-min=12.0: il minos del binario deve combaciare con
# LSMinimumSystemVersion del plist, altrimenti dyld rifiuta l'app sui macOS più
# vecchi di quello di compilazione (anche se il codice gira). Senza, le guardie
# @available(macOS 13.0,*) sarebbero codice morto.
clang -fobjc-arc -O2 -mmacosx-version-min=12.0 -framework Cocoa -framework CoreGraphics -framework ApplicationServices -framework Carbon -framework IOKit -framework ServiceManagement -framework CoreLocation -framework QuartzCore \
  -o "$MACOS/BrightSync" \
  main.m BSAppDelegate.m BSEngine.m BSGammaBackend.m BSDDCBackend.m BSMonitorProfile.m BSEventTap.m BSSolar.m

# risorse: icona app (.icns) + logo per la barra dei menu
[ -f BrightSync.icns ] && cp BrightSync.icns "$RES/BrightSync.icns"
[ -f logo-app.png ]   && cp logo-app.png   "$RES/logo-app.png"

# profili monitor built-in (auto-DDC e altre ottimizzazioni per-modello)
if [ -d Profiles ]; then
  mkdir -p "$RES/Profiles"
  cp Profiles/*.json "$RES/Profiles/" 2>/dev/null || true
fi

# firma: certificato stabile (permesso persistente tra le build), altrimenti ad-hoc
IDENTITY="BrightSync Self-Signed"
if security find-identity 2>/dev/null | grep -q "$IDENTITY"; then
  codesign --force --sign "$IDENTITY" "$APP" >/dev/null 2>&1 && echo "firmato con \"$IDENTITY\""
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
  echo "firma ad-hoc (cert stabile assente: lancia ./make-cert.sh)"
fi

echo "OK -> $APP"

# Se l'app è già installata in /Applications (percorso stabile per il permesso
# Accessibilità), aggiorna anche quella copia. Non forza l'installazione: copia
# solo se esiste già. NB: si chiude l'istanza in esecuzione PRIMA di rimpiazzare
# il bundle (rimuovere l'eseguibile di un processo attivo lo terminerebbe), poi
# si riavvia, così l'app gira sempre la versione appena compilata.
if [ -d "/Applications/BrightSync.app" ]; then
  WAS_RUNNING=$(pgrep -x BrightSync >/dev/null && echo yes || echo no)
  # pkill esce 1 se non c'è nessun processo (app chiusa): solo quello si ignora
  pkill -x BrightSync 2>/dev/null || { rc=$?; [ "$rc" -eq 1 ] || exit "$rc"; }; sleep 0.4
  # aggiornamento IN-PLACE (rsync), senza rm: cancellare il bundle farebbe
  # purgare a macOS il permesso Accessibilità concesso. Così invece resta.
  rsync -a --delete "$APP/" "/Applications/BrightSync.app/" \
    && echo "aggiornata /Applications/BrightSync.app (in-place)"
  if [ "$WAS_RUNNING" = "yes" ]; then open "/Applications/BrightSync.app"; echo "riavviata"; fi
fi
