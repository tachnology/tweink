# First-Time Installation Guide: DasungTouch (macOS)

Get touch working on your **DASUNG Paperlike 103** (or other Dasung Paperlike touch monitor) on Apple Silicon or Intel Macs in about 3 minutes.

---

## Step 1: Plug In the Monitor With the Right Cable & Port

1. Use a **full-featured USB-C to USB-C cable** (supports DisplayPort Alt-Mode video **and** USB data, such as the cable included with the Paperlike 103). Charge-only USB-C cables carry power only and will not transmit touch.
2. Plug the cable into the **upper USB-C port** on the Paperlike 103 (the lower USB-C port is auxiliary power only).
3. Plug the other end directly into a Thunderbolt / USB-C port on your Mac. Avoid HDMI-only adapters (HDMI has no USB data path for touch).

---

## Step 2: Build & Install `DasungTouch.app`

### Option A — Build from source (recommended for GitHub users)
1. Install Apple's Command Line Tools if you haven't already:
   ```bash
   xcode-select --install
   ```
2. Clone this repo and build the signed app bundle:
   ```bash
   git clone <your-repo-url> dasung-touch
   cd dasung-touch
   ./build.sh
   ```
   This builds `dist/DasungTouch.app` and signs it locally so macOS remembers your privacy permissions across rebuilds.
3. Install into `/Applications` and start automatically at login (optional):
   ```bash
   ./install.sh
   ```
   *(Or skip `./install.sh` and simply open `dist/DasungTouch.app` manually.)*

### Option B — Opening a prebuilt `.app`
If you copied `DasungTouch.app` into `/Applications`:
- The first time you open an ad-hoc signed app, macOS Gatekeeper may warn you. Right-click `/Applications/DasungTouch.app` → **Open** (or go to **System Settings → Privacy & Security → Open Anyway**).

---

## Step 3: Grant Input Monitoring Permission

macOS blocks apps from reading USB HID touch sensors until you allow **Input Monitoring**:

1. Click the **hand icon** in the top-right macOS menu bar.
2. Click **Grant Input Monitoring Permission…**.
3. In **System Settings → Privacy & Security → Input Monitoring**, toggle **DasungTouch** **ON**.
   - If `DasungTouch` isn't listed yet, click **+** and select `/Applications/DasungTouch.app` (or `dist/DasungTouch.app`).

---

## Step 4: Grant Accessibility Permission

macOS requires **Accessibility** permission so `DasungTouch` can send taps, drags, scrolls, and zoom gestures to the Paperlike screen:

1. Click the **hand icon** in the menu bar again.
2. Click **Grant Accessibility Permission…**.
3. In **System Settings → Privacy & Security → Accessibility**, toggle **DasungTouch** **ON**.
4. **Quit & Reopen** `DasungTouch` once from the menu bar (**Quit DasungTouch**, then reopen `/Applications/DasungTouch.app`) so both permissions take effect cleanly.

---

## Step 5: Verify Detection & Test Your First Touch

1. Check the menu bar icon: when your Paperlike 103 is detected, the icon turns into a **filled hand** (`hand.tap.fill`), and the first menu line shows:
   `Connected: USB2IIC_CTP_CONTROL (1a86:e5e3)`
   and **Target Display: Paperlike103**.
2. Tap anywhere on the Paperlike 103 screen to test single click, and drag one finger to scroll.
3. *(Optional Terminal verification)*:
   ```bash
   /Applications/DasungTouch.app/Contents/MacOS/DasungTouch --inspect
   ```
   You should see `Input Monitoring=granted`, `Accessibility=granted`, `Paperlike103`, and `USB2IIC_CTP_CONTROL (1a86:e5e3) -> HID Multi-Touch Digitizer`.

---

## Step 6: Choose Mode, Rotation & Calibrate (Optional)

- **Tablet Mode (default):** 1-finger drag scrolls smoothly with momentum, tap clicks, hold + move drags, hold + lift right-clicks, 2-finger pinch zooms, 3-finger swipe triggers Mission Control / App Exposé / Spaces.
- **Desktop Mode:** 1-finger drag selects text / drags windows directly like a mouse; hold right-clicks. Switch anytime in the menu bar under **Interaction Mode**.
- **Multiple external displays:** Click **Pair Touchscreen by Tap…** and tap the crosshair on your Paperlike 103.
- **Off-center taps or portrait orientation:** Click **4-Corner Calibration…** and tap each of the 4 crosshairs on the Paperlike screen (works in 0°, 90°, 180°, and 270° rotation). Use **Axes & Gestures → Flip X / Flip Y / Swap X/Y** only if a specific hardware revision has mirrored axes.

---

## Step 7: Optimize E-Ink Contrast & Eliminate Flicker (Recommended)

macOS draws smooth animations, blurred sidebars, font smoothing, and GPU dithering designed for color LCDs — all of which make E-Ink look washed out or flickery. Run our 12-step optimizer:

```bash
./dasung-optimize.sh status   # Preview all 12 steps
./dasung-optimize.sh apply    # Apply automated Mac E-Ink tweaks (with backup)
```

Or use **E-Ink Optimizer ▸** directly in the `DasungTouch` menu bar. See [MAC_OPTIMIZER_GUIDE.md](MAC_OPTIMIZER_GUIDE.md) for all 12 steps and how to undo them cleanly anytime.

---

## Step 8: Start at Login & Clean Uninstall

- **Start at Login:** Click the menu bar hand icon → toggle **Start at Login** (or `./install.sh` sets up a user LaunchAgent).
- **Uninstall completely:**
  ```bash
  ./uninstall.sh
  ```
  *(Your saved calibration/profile lives in `~/.config/dasung-touch/config.json` and driver log in `~/Library/Logs/DasungTouch.log`.)*

---

## Quick Troubleshooting

| Symptom | Cause & Fix |
| --- | --- |
| Menu says *"Waiting for USB device"* | You are using a charge-only cable, an HDMI adapter, or the lower USB-C port. Switch to a full-featured USB-C cable in the **upper** USB-C port. |
| Connected, but touching does nothing | **Input Monitoring** or **Accessibility** isn't enabled, or you toggled them on without quitting/reopening `DasungTouch`. Check `--inspect`. |
| Touch moves cursor on your MacBook screen instead of Paperlike 103 | Click **Target Display** → select **Paperlike103**, or run **Pair Touchscreen by Tap…**. |
| `0xe00002e2` error in `~/Library/Logs/DasungTouch.log` | macOS TCC Input Monitoring permission hasn't been granted yet. Enable it in System Settings and relaunch. |
| Need to inspect raw USB packets | Run `/Applications/DasungTouch.app/Contents/MacOS/DasungTouch --probe --raw` in Terminal while touching the screen. |
