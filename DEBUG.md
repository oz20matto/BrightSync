# BrightSync — Architecture, diagnostics, and troubleshooting

Technical notes for developers. No personal data and nothing specific to one
machine.

## Architecture (modules)

| Module | Responsibility |
|--------|----------------|
| `main.m` | `NSApplication` bootstrap (accessory) |
| `BSAppDelegate` | UI: status item + popover with dynamic layout (`relayout`) |
| `BSEngine` | state (brightness/contrast/sharpness/warmth), persistence, automatic warmth **and brightness**, per-display backend choice |
| `BSGammaBackend` | gamma table (`CGSetDisplayTransferByFormula`) + Kelvin |
| `BSDDCBackend` | DDC/CI via `IOAVService` (VCP 0x10/0x12/0x87) + display↔service matching |
| `BSMonitorProfile` | JSON monitor profiles (match by vendor/model, capabilities) |
| `BSEventTap` | brightness keys (NX_SYSDEFINED media keys + F14/F15) |
| `BSSolar` | sunrise/sunset (mode 3 of automatic warmth/brightness, via CoreLocation) |

## How it works

1. **Display enumeration** — `CGGetActiveDisplayList`; built-in displays are skipped
   (`CGDisplayIsBuiltin`). It acts on **external** displays.
2. **Hybrid per-display backend** — for each display `BSEngine` chooses:
   - **DDC** when supported (a read probe, or forced by a profile/the UI):
     brightness via VCP `0x10`, contrast `0x12`, sharpness `0x87`; warmth stays
     on the gamma (gamma brightness = 100, color tint only);
   - **gamma** otherwise: brightness + warmth together (universal fallback).
3. **Warmth in Kelvin** — `BSGammaBackend` turns the target temperature into
   RGB multipliers (black body, Tanner Helland), anchored at the 6500K neutral
   (warmth 0 = no tint). `BSEngine` maps warmth 0–100 ↔ 6500–2700K, linear in
   mired.
4. **Monitor profiles** — `BSMonitorProfile` loads JSON from the bundle and from
   the user folder; the match (vendor/model) can force DDC and declare which
   controls to expose, with a per-control scale (`controlsMax`).
5. **Brightness keys** — a session `CGEventTap` **only** on `NSEventTypeSystemDefined`
   for the Apple media keys (codes 2/3), which it consumes; everything else passes
   through unchanged. F14/F15 (107/113) are global `RegisterEventHotKey` shortcuts
   with no modifiers (they also work while secure input is on). The tap requires
   **Accessibility**.
6. **Automatic warmth and brightness** — `BSEngine.updateAutoWarmth` /
   `updateAutoBrightness` (+ `effectiveBrightness`): *Dark mode* (watches
   `AppleInterfaceThemeChangedNotification`), *Schedule* (a one-minute timer), or
   *Dawn/dusk* (`BSSolar` + `CoreLocation`, location cached). At night the
   brightness eases down and the tint warms; by day it comes back up.
7. **Persistence** — every setting lives in `NSUserDefaults` and is reapplied
   at launch.
8. **Light/dark appearance switch** — `osascript` against *System Events* **in the background**
   (it does not block main); requires **Automation**.
9. **DDC off the main thread** — all I2C I/O (slow) runs on a dedicated serial
   queue in `BSDDCBackend`; the public methods do not block (writes are
   coalesced), so the event-tap callback is never slowed down.

## DDC/CI: writes vs reads

On Apple Silicon (`IOAVService`) DDC **writes** are reliable and **reads** often
are not (on many Samsungs they fail entirely). That is why DDC support is not
detected by reading alone: there is a **force DDC** mode (write-only), turned on
by a monitor profile or by the switch in Settings.
The `ddcprobe.m` tool is still useful to check by hand whether a display responds:

```sh
clang -fobjc-arc -framework Foundation -framework IOKit -o ddcprobe ddcprobe.m
./ddcprobe   # changes brightness over DDC and reports which displays respond
```

If the displays do **not** change under `ddcprobe`, DDC is not usable there → BrightSync
falls back to gamma on its own.

## Build requirements

- macOS 12+; `xcode-select --install` (Command Line Tools).
- `make-cert.sh` (stable signature), `make-icon.sh` (icons), `build.sh` (compile).
- ImageMagick is optional (menu-bar icon with a transparent background; otherwise the `sips` fallback).

## Troubleshooting

| Symptom | Cause / fix |
|--------|-------------------|
| Brightness media keys do nothing | Accessibility permission is off (F14/F15 do not need it). Menu → *"Grant Accessibility permission…"* and enable the app in *System Settings → Privacy & Security → Accessibility*. After you grant it, the app **attaches the tap on its own within ~2s** (poll `AXIsProcessTrusted`): **no restart**. |
| Permission granted but the keys are still dead | The keyboard may be sending the keys as F14/F15 instead of media keys — handled by `BSEventTap` via `RegisterEventHotKey` (log: "F14/F15 shortcuts registered"). Check with `log show --last 1d --predicate 'subsystem == "com.local.brightsync"'`. |
| The permission is lost on every build | Two causes: (1) an ad-hoc signature instead of the stable cert → run `./make-cert.sh`; (2) the installed bundle is **deleted** before it is copied back: deleting an app makes **macOS purge its TCC entry**. `build.sh` updates `/Applications` **in place** (`rsync`, no `rm -rf`) for exactly this reason. |
| The permission is lost after a reboot | The app is on an **external volume**: TCC is unreliable there. Install it in `/Applications` (the internal disk). |
| Contrast/sharpness never appear | They show up only when a monitor profile declares them and DDC is on. Add a JSON profile for your display (see README). |
| Sharpness is off the scale / the values look wrong | The control's DDC scale is not 0–100: set `controlsMax` in the profile (e.g. C49HG9x: sharpness 25 = OSD ×4). |
| Brightness resets after logout/restart | The system clears the gamma at logout. The app reapplies it at launch (pairing that with launch at login helps). |
| The screen is too dark and I quit the app | Relaunch and raise it, or menu → *"Reset"* (neutral, 100%) (`CGDisplayRestoreColorSyncSettings`). |
| No external display detected | The app skips built-in displays; check that the external ones are active (`CGGetActiveDisplayList`). |
| Conflict with another brightness app (e.g. Lunar/MonitorControl) | They can overwrite the gamma. Quit one of them. |
| The appearance switch does nothing / asks for a permission | **Automation → System Events** is required: *System Settings → Privacy & Security → Automation*. macOS asks the first time you click. |

## Check the permission from the terminal

```sh
# designated signing requirement (it must anchor to the certificate, not the cdhash):
codesign -d -r- BrightSync.app
# expected: identifier "<bundle-id>" and certificate leaf = H"…"
```

## Project notes

- The bundle identifier is kept constant across any rename, so the Accessibility
  authorization and the saved settings are not lost.
- The brightness VCP value (for the DDC probe) is `0x10`; the I2C packet on Apple
  Silicon uses chip `0x37`, data `0x51`, checksum seeded with `0x6E ^ 0x51`.
