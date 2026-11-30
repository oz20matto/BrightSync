# BrightSync — Security and privacy audit

Summary: **a local app, no network, no data collection. One required permission
(Accessibility) plus two optional ones (Automation, Location), each used in a
strictly limited way.** Every claim below can be checked against the sources in
this package.

## Permissions requested

| Permission | Why | Scope |
|------------|-----|-------|
| **Accessibility** | receive the keyboard brightness media keys (F14/F15 do not need it) | a single `CGEventTap` |
| **Automation → System Events** | light/dark appearance switch | one fixed AppleScript command |
| **Location** *(optional)* | calculate sunrise and sunset for automatic warmth | requested **only** if you choose "Dawn/dusk" |

No root, no helper or daemon, no kernel extension. The app runs as a normal
user. Automation and Location are **optional**: they exist only for specific
features (the appearance switch / warmth at sunrise and sunset); if you deny
them, everything else keeps working. Location is used **only** on device for
the astronomical calculation (`BSSolar`), it does **not** leave the device (the
app has no network), and it is cached as two numbers (lat/long) in `NSUserDefaults`.

## Keyboard privacy (the key point)

An app that "intercepts the keyboard" deserves a close look. An honest check:

- The event tap is registered **only** for `NSEventTypeSystemDefined` (the media
  keys): it does not receive `keyDown`, so it never sees letters or the other
  ordinary keys.
- **F14/F15** (which some keyboards send instead of the brightness media keys)
  do not go through the tap: they are two **global hotkeys** registered with
  `RegisterEventHotKey`, with no modifiers. macOS delivers only those two keys
  to the app, including while secure input is on; with a modifier (Cmd/Ctrl/Opt/Shift)
  the key does not match the hotkey and passes through normally. With no modifier,
  F14/F15 are reserved for the app: other apps do not receive them.
- **What the app does with tap events**: it reads **only** the media-key code and
  acts **only** on the brightness codes (`NX_KEYTYPE_BRIGHTNESS_UP/DOWN`, 2/3),
  which it consumes (returns `NULL`). **Every other event is returned unchanged** (`return event`).
- **Logging**: the app writes to the system log (`os_log`, subsystem `com.local.brightsync`,
  category `tap`) only tap-status events and the **direction** of a brightness
  key ("up"/"down", "key F14"/"key F15"). No other key is recorded.
- **Structural guarantee**: the app has no networking code (see below), so nothing
  can leave the machine.

(Reference: `BSEventTap.m`, functions `tapCallback`, `hotKeyHandler`, and `registerHotKeys`.)

## Light/dark appearance switch

The switch runs **one fixed AppleScript command** (`set dark mode to
true/false` on *System Events*), via `osascript` **in a separate process, in the
background** (so the Automation prompt does not block the main thread). It does
**not** run arbitrary scripts: the only interpolated value is the on/off boolean,
so there is no injection risk. It requires the **Automation** permission (macOS
asks the first time).

## Network and data

- **No network calls.** No `URLSession`/`CFNetwork`/socket in the app code.
  No telemetry, analytics, or auto-update.
- **No data collection.** Persistence is `NSUserDefaults`, on device, and it
  holds the app settings: `brightness`, `warmth`, `contrast`, `sharpness`,
  `steps`, `useDDC`, `autoWarmthMode`, `nightKelvin`, `warmStartHour`,
  `warmEndHour`, `autoBrightnessMode`, `nightBrightness`. **The only context
  data**: if you use *Dawn/dusk*, location is cached as two numbers
  (`latitude`, `longitude`) — see above. It is **removed** when no auto mode
  uses it anymore, or if you deny the permission. No other personal data.
- **File access** is limited to: `NSUserDefaults`, the bundle resources, and the
  **JSON monitor profiles** in `Resources/Profiles/` (bundle) and
  `~/Library/Application Support/BrightSync/Profiles/` (user add-ons: the app
  creates the folder if it is missing, then only reads the JSON files inside).
  No other filesystem access.

## Display control

The app uses two mechanisms, both reversible and at display level (no kernel
writes):

- **Software gamma (public CoreGraphics APIs)**: `CGSetDisplayTransferByFormula`
  and `CGDisplayRestoreColorSyncSettings`. This is the universal compatibility backend.
- **Hardware DDC/CI (private IOKit API `IOAVService*`)**: used in `BSDDCBackend.m`
  to adjust the display's real brightness/contrast/sharpness (the same commands
  as the physical menu, standard DDC/CI VCP). ⚠️ **Transparency note**: `IOAVService*`
  is **not** a public API documented by Apple (it is also how MonitorControl/Lunar
  do DDC on Apple Silicon, where no public alternative exists). It sends only
  standard DDC/CI I2C commands to the display; no privileged access to the system.
  If you prefer to avoid it, turn off "Hardware brightness (DDC)" and the app
  uses only the public gamma path.
- `ddcprobe.m` remains a separate, optional diagnostic tool.

## Dependencies and origin

- **Zero third-party dependencies.** System frameworks only: `Cocoa`,
  `CoreGraphics`, `ApplicationServices`, `IOKit`, `ServiceManagement` (launch at
  login), `CoreLocation` (sunrise/sunset, optional).
- **No prebuilt binary** in this package: it is compiled from source with
  `clang` (Command Line Tools).

## Code signing

- The app signs with a **local self-signed certificate** (`make-cert.sh`), only
  so the Accessibility authorization stays stable across builds on the same machine.
- The **private key stays in the developer's keychain and is NOT included**
  in this package. Each developer generates their own.
- The `.p12` password in `make-cert.sh` is generated at random on every run:
  it only carries the temporary `.p12` until the keychain import, it is not
  saved, and it is not written into the repository.
- The import limits key access **to `codesign` only** (`-T /usr/bin/codesign`,
  **without** `-A`): no other app can use the signing key without a prompt.
- The certificate is **not** notarized or trusted by Gatekeeper: a local build,
  not meant for distribution to end users as it stands.

## Notes for reviewers

- The Accessibility authorization is powerful on its own (it would allow a tap
  on every key): the guarantee is in the **code**, where the tap mask contains
  only `NSEventTypeSystemDefined`, the app acts only on the brightness keys, and
  it saves or transmits nothing (see above).
- For a full check: read `tapCallback`/`install` and `hotKeyHandler`/`registerHotKeys` in `BSEventTap.m` and the
  DDC commands in `BSDDCBackend.m`.

## Quick verification commands

```sh
# NB: the greps exclude ddcprobe.m, a SEPARATE diagnostic tool that is NOT
# compiled into the app (build.sh does not include it); it uses printf only there, by hand.
grep -rn "URLSession\|CFNetwork\|socket(" --exclude=ddcprobe.m *.m   # expected: nothing
grep -rn "IOAVService" BSDDCBackend.m                                # hardware DDC (private API)
grep -rn "fopen\|writeToFile\|NSLog\|printf\|fprintf" --exclude=ddcprobe.m *.m  # expected: no logging to a file
grep -rn "os_log" --exclude=ddcprobe.m *.m                          # tap status and brightness-key direction only
grep -rn "osascript\|set dark mode" --exclude=ddcprobe.m *.m         # one fixed command (appearance switch)
```
