# First-Time Installation Guide: tweink (macOS)

Get touch, panel control, and display optimization working on your **DASUNG Paperlike 103** (or other DASUNG Paperlike, Onyx Boox Mira/Mira Pro, Bigme, Modos, Waveshare, or generic USB-C touch E-Ink monitor) on Apple Silicon or Intel Macs (macOS 13+) in about 3 minutes.

---

## Step 1: Plug In the Monitor With the Right Cable & Port

1. Use a **full-featured USB-C to USB-C cable** (supports DisplayPort Alt-Mode video **and** USB data, such as the cable included with the Paperlike 103). Charge-only USB-C cables carry power only and will not transmit touch or serial data.
2. On **DASUNG Paperlike 103**, plug the cable into the **upper USB-C port** (the lower USB-C port is auxiliary power only).
3. Plug the other end directly into a Thunderbolt / USB-C port on your Mac. Avoid HDMI-only adapters (HDMI has no USB data path for touch).

---

## Step 2: Install `Tweink.app`

### Option A — Pre-built Universal `.dmg` *(Recommended, no Xcode required)*
1. Download **`Tweink-1.2.0-universal.dmg`** from [GitHub Releases](https://github.com/tachnology/tweink/releases/latest) (Universal `arm64` + `x86_64`).
2. Open the DMG and drag **`Tweink.app`** into **`Applications`**.
3. **First launch (ad-hoc signed, not Apple-notarized yet):**
   - Open `/Applications/Tweink.app`.
   - If macOS Gatekeeper blocks it, go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.
   - Alternatively, clear the download quarantine attribute in Terminal:
     ```bash
     xattr -dr com.apple.quarantine /Applications/Tweink.app
     ```

### Option B — Build from source
Requires Xcode Command Line Tools (`xcode-select --install`):
```bash
git clone https://github.com/tachnology/tweink.git
cd tweink
./build.sh
```
This builds `dist/Tweink.app` with a strict ad-hoc `cdhash` signature. To install into `/Applications/Tweink.app` and start automatically at login, run:
```bash
./install.sh
```
*(Or skip `./install.sh` and open `dist/Tweink.app` directly.)*

---

## Step 3: Grant Input Monitoring Permission

macOS blocks apps from reading USB HID touch sensors until you allow **Input Monitoring** (Privacy & Security lists the app as **tweink**; its internal binary is `Contents/MacOS/DasungTouch`):

1. Click the **hand icon** in the top-right macOS menu bar.
2. Click **Grant Input Monitoring Permission…**.
3. In **System Settings → Privacy & Security → Input Monitoring**, toggle **tweink** **ON**.
   - If **tweink** isn't listed yet, click **+** and select `/Applications/Tweink.app` (or `dist/Tweink.app` if running from a source build).

---

## Step 4: Grant Accessibility Permission

macOS requires **Accessibility** permission so **tweink** can inject native clicks, drags, scrolls, and multi-touch gestures onto your E-Ink screen:

1. Click the **hand icon** in the menu bar again.
2. Click **Grant Accessibility Permission…**.
3. In **System Settings → Privacy & Security → Accessibility**, toggle **tweink** **ON**.
4. **Quit & Reopen** **tweink** once from the menu bar (**Quit tweink**, then reopen `/Applications/Tweink.app`) so both permissions take effect cleanly.

---

## Step 5: Verify Detection & Test Your First Touch

1. Check the menu bar icon: when your monitor is detected, the icon turns into a **filled hand** (`hand.tap.fill`), and the first menu line shows:
   `Connected: USB2IIC_CTP_CONTROL (1a86:e5e3)`
   and **Target Display: Paperlike103** (or your connected monitor).
2. Tap anywhere on the E-Ink screen to test single click, and drag one finger to scroll.
3. *(Optional Terminal verification)*:
   ```bash
   /Applications/Tweink.app/Contents/MacOS/DasungTouch --inspect
   ```
   You should see `Input Monitoring=granted`, `Accessibility=granted`, your target display, and your connected HID digitizer.

---

## Step 6: Choose Mode, Rotation & Calibrate (Optional)

You can adjust all driver, panel, and calibration settings either from the **tweink** window (**Open tweink…**) or directly from the menu bar:

- **Tablet Scroll Mode *(default)*:** 1-finger drag scrolls smoothly with momentum, tap clicks, hold + move drags, hold + lift right-clicks, 2-finger pinch zooms (`⌘+` / `⌘-`), and 3-finger swipe triggers Mission Control / App Exposé / Spaces.
- **Desktop Pointer Mode:** 1-finger drag selects text / drags windows directly like a mouse; hold right-clicks. Switch anytime in the **Touch** tab or menu bar under **Interaction Mode**.
- **Multiple external displays:** Click **Pair by tap** (**Pair Touchscreen by Tap…** in the menu bar) and tap the crosshair on your E-Ink screen.
- **Off-center taps or portrait orientation:** Click **4-corner calibration** (**4-Corner Calibration…**) and tap each of the 4 crosshairs on the screen (works in `0°`, `90°`, `180°`, and `270°` rotation). Use **Axes & Gestures → Flip X Axis / Flip Y Axis / Swap X / Y Axes** only if a specific hardware revision has mirrored axes.

---

## Step 7: Optimize E-Ink Contrast & Eliminate Flicker (Recommended)

macOS draws smooth animations, blurred sidebars, font smoothing, and GPU dithering designed for color LCDs — all of which make E-Ink look washed out or flickery. Run our 12-step optimizer:

- **In the app:** Open **tweink → Optimizer** tab (or **E-Ink Optimizer ▸** in the menu bar) and click **Apply 8 E-Ink tweaks** (**Apply Recommended E-Ink Preset (Steps 1–8)**).
- **From Terminal:**
  ```bash
  /Applications/Tweink.app/Contents/MacOS/DasungTouch --optimize-status   # Audit all 12 steps
  /Applications/Tweink.app/Contents/MacOS/DasungTouch --optimize-apply    # Apply Steps 1–8 (with backup)
  ```
  *(Inside a source checkout, `./dasung-optimize.sh status` and `./dasung-optimize.sh apply` work as shorthand wrappers.)*

See [MAC_OPTIMIZER_GUIDE.md](MAC_OPTIMIZER_GUIDE.md) for all 12 steps and how to undo them cleanly anytime.

---

## Step 8: Start at Login & Clean Uninstall

- **Start at Login:** Open the menu bar hand icon → toggle **Start at Login** (or `./install.sh` sets up a user LaunchAgent).
- **Uninstall (DMG install):** Turn off **Start at Login**, quit **tweink**, and move `/Applications/Tweink.app` to the Trash.
- **Uninstall (source `./install.sh` install):**
  ```bash
  ./uninstall.sh
  ```
  *(Your saved calibration/profile lives in `~/.config/dasung-touch/config.json`, optimizer backup in `~/.config/dasung-touch/optimizer-backup.json`, and driver log in `~/Library/Logs/DasungTouch.log`.)*

---

## Quick Troubleshooting

| Symptom | Cause & Fix |
| --- | --- |
| macOS Gatekeeper blocks first launch (`"Tweink" Not Opened` / `is damaged`) | `Tweink.app` is ad-hoc signed without Apple notarization. Open **System Settings → Privacy & Security → Open Anyway**, or run `xattr -dr com.apple.quarantine /Applications/Tweink.app`. |
| Menu says *"tweink: Waiting for USB touch / E-Ink device"* | You are using a charge-only cable, an HDMI adapter, or the lower USB-C port on Paperlike 103. Switch to a full-featured USB-C cable in the **upper** USB-C port. |
| Connected, but touching does nothing | **Input Monitoring** or **Accessibility** isn't enabled for **tweink**, or you toggled them on without quitting/reopening. Run `--inspect` and restart **tweink**. |
| Touch moves cursor on your MacBook screen instead of the E-Ink display | Click **Target Display** → select your E-Ink display, or run **Pair Touchscreen by Tap…**. |
| `0xe00002e2` error in `~/Library/Logs/DasungTouch.log` | macOS TCC Input Monitoring permission hasn't been granted yet. Enable it in System Settings and relaunch. |
| Need to inspect raw USB packets | Run `/Applications/Tweink.app/Contents/MacOS/DasungTouch --probe --raw` in Terminal while touching the screen. |
