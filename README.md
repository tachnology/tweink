# tweink (tweak eink) — Open Core

Native macOS universal USB-C multi-touch driver, manual E-Ink panel controller, 12-step macOS E-Ink optimizer, and USB/HID diagnostic toolkit for **DASUNG Paperlike**, **Onyx Boox Mira**, **Bigme**, **Modos**, **Waveshare**, and compatible USB-C HID touch displays.

> **Unofficial · Open-Source MIT.** Not affiliated with DASUNG, Onyx BOOX, Bigme, Modos, or Waveshare. Independent software written from scratch using public macOS APIs. Brand and product names are trademarks of their respective owners, used solely to identify compatible hardware.

- **First time installing?** Follow the [Step-by-Step Installation Guide](docs/INSTALL_GUIDE.md).
- **Want crisper contrast and zero flicker?** See the [12-Step Mac E-Ink Optimizer Guide](docs/MAC_OPTIMIZER_GUIDE.md).
- **Technical deep dive:** See [How Windows Drives USB HID Touch vs. macOS](docs/WINDOWS_PROTOCOL.md).

## What's Included in Open Core (MIT)

- **Universal USB-C Multi-Touch Driver**: Implements the full Windows HID multi-touch enumeration handshake (`0x0D/0x55`, 256-byte THQA `0xFF00/0xC5`, `0x0D/0x52 = 2`, `0x57 = 1`, `0x58 = 1`) plus raw USB interrupt-IN fallback for driverless touchscreens.
- **Native macOS Gestures**: Tablet Scroll & Desktop Pointer modes, single/double/triple tap, long-press right-click or drag, 2-finger pan scroll with momentum, 2-finger pinch zoom (`Cmd+`/`Cmd-`), 3-finger Space/Mission Control/App Exposé swipes, and tap-to-wake without click-through.
- **Multi-Display Pairing & 4-Corner Affine Calibration**: Automatically detects external E-Ink displays across `0°/90°/180°/270°` rotations and negative Quartz origins, with one-tap display pairing and a high-contrast 4-corner affine calibration wizard.
- **Manual E-Ink Panel Control**:
  - **DASUNG CH340 Serial (`1a86:7523`)**: Direct `5FF5...A0FA` control for refresh modes (`Auto`, `Text`, `Image`, `Active`), hardware contrast (`1–9`), `C` ghost-clear, and frontlight presets (`Off`, `Cold`, `Warm`, `Mixed` + brightness & warmth).
  - **Onyx Boox Mira / Mira Pro HID (`0416:5020`)**: Direct USB HID report control for refresh modes, contrast (`0–15`), full clear, and cold/warm frontlight.
  - **JSON-Extensible Panel Catalog**: Add custom monitor profiles in `~/.config/dasung-touch/panels/*.json`.
- **12-Step Mac E-Ink Optimizer**: Disables GPU temporal dithering (`IOMobileFramebuffer` `enableDither`) on the target display, turns off font smoothing and macOS animations, sets a pure white display-specific wallpaper, and deep-links to Accessibility/Display settings — with automatic backup and one-click restore.
- **Coral Desktop Studio (`Tweink.app`)**: Interactive hardware stage with live touch ink ripples, `E-Ink still mode`, hardened CSP/sandboxed `WKWebView`, and PII-redacted diagnostic support bundles (`--export-support-bundle`).

## Hardware Connection Checklist

1. Use a **full-featured USB-C to USB-C cable** supporting DisplayPort Alt Mode + USB data (charge-only cables carry no touch or serial data).
2. On **DASUNG Paperlike 103**, plug into the **upper USB-C port** (the lower port is auxiliary power only).
3. Avoid HDMI-only cables or unpowered adapters that strip USB data lanes if you need touch or USB panel control.

## Build & Verify

Requires macOS 13+ (Apple Silicon or Intel) and Xcode Command Line Tools (`swift`).

```bash
# Run unit tests (Swift Testing; full Xcode installs can omit the -Xswiftc -plugin-path flags)
swift test --enable-swift-testing --disable-xctest \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing

# Build universal signed app bundle and DMG installer
./scripts/build-dmg.sh

# Or build single-arch app bundle at dist/Tweink.app (strict ad-hoc cdhash signature)
./build.sh

# Signed release build with Developer ID (for notarization)
./scripts/build-dmg.sh --sign-identity="Developer ID Application: Your Name (TEAMID)"

# Run built-in self-tests
dist/Tweink.app/Contents/MacOS/DasungTouch --self-test

# Inspect connected displays, USB devices, HID descriptors, and TCC permissions
dist/Tweink.app/Contents/MacOS/DasungTouch --inspect

# Query live CH340 panel registers
dist/Tweink.app/Contents/MacOS/DasungTouch --panel-status

# Export PII-redacted diagnostic support bundle (scrubs usernames, serials, IPs, emails, port paths)
dist/Tweink.app/Contents/MacOS/DasungTouch --export-support-bundle

# Audit, apply (with backup), or revert the 12-step Mac E-Ink optimizer
./dasung-optimize.sh status
./dasung-optimize.sh apply
./dasung-optimize.sh revert
```

Optional installation into `/Applications/Tweink.app` with LaunchAgent autostart:

```bash
./install.sh
# To remove later:
./uninstall.sh
```

## Diagnostics & Capturing New Hardware Revisions

```bash
# 1. Inspect HID descriptors and display matching
dist/Tweink.app/Contents/MacOS/DasungTouch --inspect

# 2. Stream decoded touch contacts and raw hex HID packets (read-only)
dist/Tweink.app/Contents/MacOS/DasungTouch --probe --raw

# 3. Capture raw USB interrupt-IN packets for driverless touch controllers
dist/Tweink.app/Contents/MacOS/DasungTouch --capture=VID:PID:0 --seconds=45
```

## Permissions Required

Grant both permissions to `tweink` in **System Settings → Privacy & Security**:
- **Input Monitoring**: Required to read touch reports from USB HID digitizers on macOS.
- **Accessibility**: Required to inject synthetic clicks, drags, scrolls, and multi-touch gestures.

## Security

- Default ad-hoc builds pin `codesign` to the binary's `cdhash` (never a loose bundle-ID-only TCC requirement).
- `WKWebView` runs with strict CSP (`default-src 'none'; connect-src 'none'`), zero `innerHTML`, locked local file navigation, and typed `callAsyncJavaScript` argument passing.
- All configuration (`~/.config/dasung-touch/config.json`), rotating logs (`~/Library/Logs/DasungTouch.log`), and exported support bundles are written with `0600` permissions and symlink protection (`O_NOFOLLOW`).

## License

MIT License — see [LICENSE](LICENSE).
