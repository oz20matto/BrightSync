# BrightSync

<p align="center"><img src="docs/hero.png" alt="BrightSync menu-bar popover with Work, Movie, Gaming and Night presets, and sliders for brightness, contrast, sharpness and warmth" width="760"></p>

<p align="center">
  <img alt="macOS 12+" src="https://img.shields.io/badge/macOS-12%2B-555555">
  <img alt="Apple Silicon · Intel" src="https://img.shields.io/badge/Apple%20Silicon%20%C2%B7%20Intel-555555">
  <img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-555555">
</p>

BrightSync controls the brightness, contrast, sharpness and color temperature of external displays from the menu bar, driven by the keyboard brightness keys. It is for external displays that macOS leaves without those controls.

## Why

macOS does not apply the brightness keys to an external display, Night Shift does not reach every external display, and DDC/CI sometimes does not answer. BrightSync uses both paths:

- **Hardware DDC/CI**, when the display answers, sets real brightness, contrast and sharpness (the same controls as the monitor's own menu).
- **Software gamma** (CoreGraphics) is the fallback on any display, including when DDC does not answer.

Warmth always goes through gamma, in kelvin.

## Features

- Presets Work, Movie, Gaming and Night. One click sets brightness, contrast, sharpness and color temperature.
- Brightness keys, including F14 and F15, on every external display together.
- Contrast and sharpness when a monitor profile declares them and DDC is driving the display.
- Warmth in kelvin: 6500 K neutral, down to 2700 K warm.
- Auto warmth and Auto brightness. Each can be Off, Dark mode, Schedule or Dawn/dusk; Dawn/dusk computes sunrise and sunset locally from your location.
- An on-screen brightness indicator when the brightness keys change the value.
- Smooth gamma transitions. A DDC brightness change is a step; the display runs its own ramp.
- Launch at login.
- A Dark mode switch for the macOS appearance.
- Monitor profiles you can add without changing the app.

## Requirements

- macOS 12 or later (Apple Silicon or Intel).
- Command Line Tools (`xcode-select --install`). A full Xcode install is not required.
- An external display. Hardware DDC/CI runs on Apple Silicon through the private `IOAVService` API ([`BSDDCBackend.m`](BSDDCBackend.m)). On Intel, and on displays that do not answer DDC, the software gamma fallback covers brightness and warmth.
- ImageMagick is optional. `make-icon.sh` uses it for the app icon and the popover logo, and falls back to `sips` when it is absent.

## Install and build

Once:

```sh
./make-cert.sh    # self-signed certificate in the login keychain; see below
./make-icon.sh    # BrightSync.icns and the popover logo, from logo-src.png
./build.sh        # compile and write BrightSync.app
open ./BrightSync.app
```

After that, `./build.sh` is enough. If `/Applications/BrightSync.app` is already there, `build.sh` updates that copy in place and relaunches it when it was running. It does not copy the app into `/Applications` on its own.

## Code signing and Gatekeeper

There is no prebuilt binary. You compile the app on your machine.

[`make-cert.sh`](make-cert.sh) creates a self-signed code-signing certificate in the login keychain. It exists so the signing identity stays stable and the Accessibility permission survives rebuilds. It is not an Apple Developer certificate, and the app is not notarized.

An app you build on your own machine has no quarantine attribute, so Gatekeeper does not block it. If the bundle reaches another Mac by download or AirDrop, it gets the quarantine attribute and Gatekeeper rejects it. Build again on that Mac, or allow it once under System Settings › Privacy & Security › Open Anyway.

Without the certificate, [`build.sh`](build.sh) signs ad hoc, and Accessibility has to be granted again after every build.

The signing key is limited to `codesign`, and the rest of the signing notes are in [SECURITY.md](SECURITY.md).

## First launch

macOS asks for Accessibility. The app needs it only to receive the brightness media keys. F14 and F15 work without it. Until it is granted, the popover shows `⌨︎ Grant Accessibility permission…`. Once it is granted, that line disappears.

The Dark mode switch asks for Automation the first time you use it.

Location is requested only for Dawn/dusk. If no location is available, the popover shows `No location: allow Location access for Dawn/dusk.`

## Usage

Click the ☀ item in the menu bar (it shows the current brightness) to open the popover. Contrast and Sharpness are hidden unless a monitor profile declares them and DDC is driving the display. Settings are saved and applied again on the next launch.

| Control | What it does |
|---------|----------------|
| Work, Movie, Gaming, Night | Sets brightness, contrast, sharpness and color temperature together. |
| Brightness | Slider, or the brightness keys (including F14 and F15), on every external display. |
| Contrast, Sharpness | Shown only when a profile lists them and DDC is active. |
| Warmth | Slider from 6500 K (neutral) to 2700 K (warm). |
| ▸ Settings | Reveals the rows below. ▾ Settings hides them. |
| Auto warmth | Off, Dark mode, Schedule or Dawn/dusk. |
| Night warmth | Target for auto warmth: 3500 K, 4000 K, 4500 K or 5000 K. |
| Auto brightness | Same four modes. Brightness eases toward Night brightness at night and back to the brightness you set by day. |
| Night brightness | Night target, from 10% to 50%. |
| Night from / to | Hour window. Shown when Schedule is selected. |
| Dark mode | Switches the macOS light and dark appearance. |
| Hardware brightness (DDC) | Forces DDC where writes work and reads do not. A profile that forces it shows `Hardware brightness (DDC) · profile` and disables the switch. |
| Launch at login | Registers a login item (`SMAppService`, macOS 13 or later). |
| Key sensitivity | Steps across the full travel: 12, 16, 24, 32 or 48. |
| Reset | Clears the gamma dim, returns to neutral at 100%, and turns Auto warmth and Auto brightness off. |
| Quit | Quits the app. |

While Auto warmth is on, the warmth slider is disabled and its label includes `(auto)`. While Auto brightness is on, the brightness label shows the live value (for example `Brightness · 40% (auto)`) and that slider is disabled.

Dark mode follows the system appearance. When macOS Appearance is Automatic, the system already switches at sunset, and BrightSync follows that. Schedule uses the Night from / to window, with a ramp at the edges. Dawn/dusk uses sunrise and sunset calculated on the machine.

Keys, presets and the auto modes animate the gamma change. DDC brightness still steps, because the display runs its own ramp.

## Monitor profiles

Contributions are welcome. A profile is one JSON file. This is the built-in [`Profiles/samsung-c49hg9x.json`](Profiles/samsung-c49hg9x.json):

```json
{
  "name": "Samsung C49HG9x",
  "vendorID": 19501,
  "modelID": 3678,
  "nameMatch": "C49HG9",
  "forceDDC": true,
  "nativeKelvin": 6462,
  "controls": ["brightness", "contrast", "sharpness"],
  "controlsMax": { "contrast": 75, "sharpness": 25 }
}
```

[`BSMonitorProfile.m`](BSMonitorProfile.m) checks each field's type (numbers are any JSON number; booleans count as numbers too). A field of the wrong type falls back to the default below.

| Field | Meaning |
|-------|---------|
| `name` | Label. A non-string becomes `(unnamed)`. |
| `vendorID` | Display vendor id. A non-number becomes -1, which is ignored during matching. |
| `modelID` | Display model id. Same rule as `vendorID`. |
| `nameMatch` | Optional substring of the display name. The comparison is case-insensitive. |
| `forceDDC` | When true, force hardware DDC for this display (writes, even if reads fail). Default false. |
| `nativeKelvin` | Native white point in kelvin. A non-number becomes 0 (unknown). It is stored and not applied. |
| `controls` | Controls to expose: `brightness`, `contrast`, `sharpness`. Non-strings are dropped. If none remain, the profile exposes `brightness` only. |
| `controlsMax` | DDC maximum per control (name to number). Other entries are dropped. A missing or non-positive maximum is treated as 100. |

At least one of `vendorID`, `modelID` and `nameMatch` must be set. Each field that is set has to match, with one exception: if macOS reports no name for the display, `nameMatch` is skipped as long as `vendorID` or `modelID` is set. User profiles are loaded first, so a file for the same display overrides the built-in one.

Built-in profiles live in [`Profiles/`](Profiles/) and are copied into the app bundle. Add your own under `~/Library/Application Support/BrightSync/Profiles/`.

To propose a profile, open a pull request that adds a JSON file under `Profiles/`. To see whether a display answers DDC, build [`ddcprobe.m`](ddcprobe.m) as in [DEBUG.md](DEBUG.md):

```sh
clang -fobjc-arc -framework Foundation -framework IOKit -o ddcprobe ddcprobe.m
./ddcprobe   # changes brightness over DDC and reports which displays respond
```

## Privacy and security

No network, no telemetry, no third-party dependencies. System frameworks only.

The private IOKit API `IOAVService` is used only to send standard DDC/CI commands, as other open-source monitor tools do on Apple Silicon.

Location is used only for Dawn/dusk, and only on the machine.

[SECURITY.md](SECURITY.md) is the permission and signing audit. [DEBUG.md](DEBUG.md) is the architecture and the troubleshooting notes.

## Project layout

| File | Role |
|------|------|
| `main.m` | App bootstrap (menu bar only) |
| `BSAppDelegate.*` | UI: status item and adaptive popover |
| `BSEngine.*` | Central state, persistence, auto warmth and auto brightness |
| `BSGammaBackend.*` | Software gamma (universal) and kelvin |
| `BSDDCBackend.*` | Brightness, contrast and sharpness over hardware DDC |
| `BSMonitorProfile.*` | Monitor profiles (JSON) |
| `BSEventTap.*` | Brightness keys (media keys and F14/F15) |
| `BSSolar.*` | Sunrise and sunset for Dawn/dusk |
| `Profiles/*.json` | Built-in monitor profiles |
| `Localization/` | English base and translations (`it.lproj`) |
| `docs/hero/` | Renders `docs/hero.png` from the popover |
| `build.sh` / `make-cert.sh` / `make-icon.sh` | Build, signing, icons |
| `ddcprobe.m` | DDC/CI diagnostic |
| `SECURITY.md` / `DEBUG.md` | Security audit; architecture and troubleshooting |

## Localization

English is the base language. `NSLocalizedString` keys are the English strings, so [`Localization/en.lproj/Localizable.strings`](Localization/en.lproj/Localizable.strings) is empty on purpose. Italian is included in [`Localization/it.lproj`](Localization/it.lproj).

To add a language, create `Localization/<code>.lproj/` with `Localizable.strings` (English key, translated value) and `InfoPlist.strings` for the permission prompts. [`build.sh`](build.sh) copies every `Localization/*.lproj` into the app bundle.

## License

[MIT License](LICENSE).

Copyright (c) 2026 Ozon LLP ([ozonllp.com](https://ozonllp.com))
