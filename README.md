# tweink — tweak eink for macOS

**Native macOS USB-C multi-touch driver, hardware E-Ink panel controller, and 12-step macOS E-Ink optimizer.**

[![Latest Release](https://img.shields.io/github/v/release/tachnology/tweink?style=flat-square&color=1f2937)](https://github.com/tachnology/tweink/releases/latest)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B%20(Apple%20Silicon%20%26%20Intel)-111111?style=flat-square)
![Swift](https://img.shields.io/badge/Swift-5.10%2B-b34532?style=flat-square)
![License: MIT](https://img.shields.io/badge/License-MIT-2d6a4f?style=flat-square)
![Open Core](https://img.shields.io/badge/Edition-Open%20Core-555555?style=flat-square)

**Download:** [Tweink-1.2.0-universal.dmg](https://github.com/tachnology/tweink/releases/latest/download/Tweink-1.2.0-universal.dmg) (Universal Apple Silicon & Intel, macOS 13+) · [All Releases & SHA-256](https://github.com/tachnology/tweink/releases/latest)

<p align="center">
  <img src="docs/screenshots/touch-stage.png" alt="tweink Coral Desktop Studio — Paperlike 103 interactive touch stage, hardware panel controls, and touch driver settings" width="100%">
</p>

## Why I built tweink

When I first plugged a **DASUNG Paperlike 103** 60Hz E-Ink monitor into my MacBook, I fell in love with the screen immediately. Reading, writing, and coding on reflective 60Hz paper felt calm in a way no backlit panel ever has.

The only thing missing on this beautiful E-Ink device was the **touch interface**. Plug the same USB-C cable into Windows and 10-finger touch works out of the box. Plug it into macOS and touches either do nothing or jump to the wrong screen.

That gap bugged me enough to dig into how Windows wakes up standard USB HID digitizers, reverse-engineer the handshake and report layouts, and build a native macOS driver from scratch. Once touch felt great, I kept going—adding direct hardware controls for DASUNG and Boox Mira panels and a reversible 12-step macOS optimizer to get rid of GPU temporal dithering and blurry gray UI haze. I open-sourced the core under MIT so any Mac user with an E-Ink monitor can enjoy the setup it deserves.

> **Unofficial · Open-Source MIT.** Not affiliated with DASUNG, Onyx BOOX, Bigme, Modos, or Waveshare. Independent software written from scratch using public macOS APIs. Product names are trademarks of their respective owners and are used only to identify compatible hardware.

---

## Feature Overview

### 1. Universal USB-C Multi-Touch Driver
Runs the full Windows HID multi-touch enumeration handshake (`0x0D/0x55`, 256-byte THQA `0xFF00/0xC5`, `0x0D/0x52 = 2`, `0x57 = 1`, `0x58 = 1`) with an automatic raw USB interrupt-IN fallback for driverless touch controllers.

| Gesture | Tablet Scroll Mode *(default)* | Desktop Pointer Mode |
|---|---|---|
| **1-finger tap / double / triple tap** | Click / double-click / triple-click | Click / double-click / triple-click |
| **1-finger drag** | Smooth scroll with momentum | Direct cursor drag / text selection |
| **1-finger long press** | Lift → right-click · Move → drag | Right-click |
| **2-finger tap** | Right-click | Right-click |
| **2-finger drag** | Pan scroll with momentum | Pan scroll with momentum |
| **2-finger pinch** | Zoom in / out (`⌘+` / `⌘-`) | Zoom in / out (`⌘+` / `⌘-`) |
| **3-finger swipe** | Spaces, Mission Control & App Exposé | Spaces, Mission Control & App Exposé |
| **Tap on sleeping screen** | Wakes display without clicking through | Wakes display without clicking through |

### 2. Direct Hardware Panel Control
Control your E-Ink monitor right from macOS without reaching for physical side buttons:
- **DASUNG CH340 Serial (`1a86:7523`)**: Switch refresh modes (`Auto`, `Text`, `Image`, `Active`), adjust hardware contrast (`1–9`), trigger `C` ghost-clear, and tune frontlight presets (`Off`, `Cold`, `Warm`, `Mixed` + brightness & warmth).
- **Onyx Boox Mira / Mira Pro HID (`0416:5020`)**: Direct USB HID control for refresh modes, contrast (`0–15`), full clear, and dual-tone frontlight.
- **Extensible JSON Panel Catalog**: Drop custom monitor definitions into `~/.config/dasung-touch/panels/*.json`.

### 3. 12-Step macOS E-Ink Optimizer (Reversible)
macOS is tuned for glossy LCD/OLED displays—temporal dithering, font smoothing halos, translucency, and slow zoom animations all cause shimmer and ghosting on E-Ink. `tweink` audits all 12 tweaks, backs up your original defaults before touching anything, applies Steps 1–8 automatically, and deep-links Steps 9–12 into System Settings.

<p align="center">
  <img src="docs/screenshots/eink-optimizer.png" alt="tweink 12-step macOS E-Ink optimizer showing clarity score, GPU dithering comparison, and reversible checklist" width="100%">
</p>

### 4. Multi-Display Pairing & 4-Corner Affine Calibration
Automatically targets external E-Ink displays across `0° / 90° / 180° / 270°` rotations and negative Quartz coordinates. Tap once to pair any touchscreen to any display, or run the high-contrast 4-corner affine calibration wizard for dead-accurate edge taps.

<p align="center">
  <img src="docs/screenshots/calibration.png" alt="tweink 4-corner affine touch calibration map and matrix readout" width="100%">
</p>

---

## Supported Hardware

| Display / Controller | Touch Driver | Hardware Panel Control | 12-Step macOS Optimizer |
|---|---|---|---|
| **DASUNG Paperlike 103 (PL103FT)** | Full 6–10pt HID (`1a86:e5e3`) | CH340 Serial (`1a86:7523`) | Yes (per-display GPU dither off) |
| **DASUNG Paperlike 13K / 253 / HD-FT** | Full HID / Absolute Fallback | CH340 Serial (`1a86:7523`) | Yes |
| **Onyx Boox Mira / Mira Pro** | Full HID Touch | Mira USB HID (`0416:5020`) | Yes |
| **Bigme B13 / B251** | Universal HID Touch | Touch & Optimizer | Yes |
| **Modos Paper Monitor** | Universal HID Touch | Touch & Optimizer | Yes |
| **Waveshare / Generic USB-C Touch** | HID + Raw USB Fallback | Touch & Optimizer | Yes |

### USB-C Connection Checklist
1. Use a **full-featured USB-C to USB-C cable** supporting DisplayPort Alt Mode + USB data (charge-only cables do not carry touch or serial data).
2. On **DASUNG Paperlike 103**, use the **upper USB-C port** (the lower port is auxiliary power only).

---

## Download & Install

### Pre-Built Universal `.dmg` *(Recommended — No Xcode Required)*

1. Download **`Tweink-1.2.0-universal.dmg`** from [GitHub Releases](https://github.com/tachnology/tweink/releases/latest) (Universal Apple Silicon `arm64` + Intel `x86_64`, macOS 13+).
2. Open the DMG and drag **`Tweink.app`** into **`Applications`**.
3. **First launch (ad-hoc signed, not Apple-notarized yet):** Open `Tweink.app` once; if macOS Gatekeeper blocks it, go to **System Settings → Privacy & Security → Open Anyway**, or clear quarantine in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Tweink.app
   ```
4. Grant **Input Monitoring** and **Accessibility** in **System Settings → Privacy & Security**, then quit (**Quit tweink** from the menu bar) and reopen `Tweink.app`.

### Permissions Required
Grant both permissions to **tweink** in **System Settings → Privacy & Security**:
- **Input Monitoring** — reads touch reports from USB HID digitizers.
- **Accessibility** — injects native macOS clicks, drags, scrolls, and multi-touch gestures.

### Build from Source

Requires **macOS 13+** (Apple Silicon or Intel) and Xcode Command Line Tools (`swift`).

```bash
# 1. Run unit tests (38 Swift Testing tests)
swift test --enable-swift-testing --disable-xctest \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing

# 2. Build Tweink.app (strict ad-hoc cdhash signature)
./build.sh

# Or build a universal arm64 + x86_64 DMG installer
./scripts/build-dmg.sh

# 3. Run built-in self-test
dist/Tweink.app/Contents/MacOS/DasungTouch --self-test

# 4. Open Tweink
open dist/Tweink.app
```

Optional installation into `/Applications/Tweink.app` with LaunchAgent autostart:

```bash
./install.sh
# Remove cleanly later:
./uninstall.sh
```

---

## CLI & Diagnostics

*If built from source without `./install.sh`, replace `/Applications/Tweink.app` with `dist/Tweink.app`.*

```bash
# Inspect connected displays, USB devices, HID descriptors & TCC status
/Applications/Tweink.app/Contents/MacOS/DasungTouch --inspect

# Stream live decoded touch contacts + raw hex HID packets (read-only)
/Applications/Tweink.app/Contents/MacOS/DasungTouch --probe --raw

# Capture raw USB interrupt-IN packets for new/driverless touch controllers
/Applications/Tweink.app/Contents/MacOS/DasungTouch --capture=VID:PID:0 --seconds=45

# Query or control a connected DASUNG CH340 panel
/Applications/Tweink.app/Contents/MacOS/DasungTouch --panel-status
/Applications/Tweink.app/Contents/MacOS/DasungTouch --panel-clear

# Export a PII-redacted support bundle (scrubs usernames, serials, IPs, emails, ports)
/Applications/Tweink.app/Contents/MacOS/DasungTouch --export-support-bundle

# Audit, apply (with backup), or revert the 12-step Mac E-Ink optimizer
/Applications/Tweink.app/Contents/MacOS/DasungTouch --optimize-status
/Applications/Tweink.app/Contents/MacOS/DasungTouch --optimize-apply
/Applications/Tweink.app/Contents/MacOS/DasungTouch --optimize-revert
# Or, inside a source checkout:
./dasung-optimize.sh status   # also supports: apply, revert
```

---

## Guides & Deep Dives

- [Step-by-Step Installation Guide](docs/INSTALL_GUIDE.md)
- [12-Step Mac E-Ink Optimizer Guide](docs/MAC_OPTIMIZER_GUIDE.md)
- [How Windows Drives USB HID Touch vs. macOS](docs/WINDOWS_PROTOCOL.md)

## Security & Privacy

- **Strict code-signing defaults:** Ad-hoc builds pin `codesign` to the binary's `cdhash` (never a loose bundle-ID-only TCC requirement). Pass `--sign-identity="Developer ID Application: ..."` for notarized releases.
- **Hardened local UI:** `WKWebView` enforces a strict CSP (`default-src 'none'; connect-src 'none'`), zero `innerHTML`, locked local file navigation, and typed `callAsyncJavaScript` argument passing.
- **Local-only & locked down:** Zero telemetry or network calls. Config (`~/.config/dasung-touch/config.json`), rotating logs (`~/Library/Logs/DasungTouch.log`), and redacted support bundles are written with `0600` permissions and symlink protection (`O_NOFOLLOW`).

## License

MIT License — see [LICENSE](LICENSE).
