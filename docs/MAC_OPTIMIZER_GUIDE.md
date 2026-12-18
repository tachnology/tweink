# tweink 12-Step macOS E-Ink Optimizer Guide

macOS renders every pixel for backlit color LCDs/OLEDs: temporal GPU dithering, sub-pixel font smoothing, translucent sidebars, fade animations, and dark-mode gradients. On a reflective E-Ink monitor like the **DASUNG Paperlike 103**, those effects cause **shimmering flicker, gray muddiness, and persistent ghosting**.

This 12-step optimizer eliminates flicker, sharpens text, and boosts perceived black-on-white contrast — **with automatic backup & 1-click undo**.

---

## Quick Start (Recommended)

### From the `tweink` Window or Menu Bar
- **In the `tweink` window (`Optimizer` tab):**
  1. Click **Apply 8 E-Ink tweaks** — backs up your original macOS defaults first.
  2. Toggle **Disable GPU dithering (target display)** **ON** so dithering is automatically disabled whenever you plug in or wake your target E-Ink monitor.
  3. Use the guided shortcuts for **Steps 9–12**.
- **From the menu bar hand icon (`E-Ink Optimizer ▸`):**
  1. Click **Apply Recommended E-Ink Preset (Steps 1–8)** — backs up your original defaults first.
  2. Turn **ON** **Disable GPU Dithering (Target Display)**.
  3. Click **Open Accessibility Display (Contrast / Transparency / Motion)…** and **Open Display Settings (True Tone / Night Shift / Scaling)…** to finish **Steps 9–12**.

### From Terminal
```bash
# Audit all 12 steps (read-only — makes no changes)
/Applications/Tweink.app/Contents/MacOS/DasungTouch --optimize-status

# Back up originals and apply Steps 1–8
/Applications/Tweink.app/Contents/MacOS/DasungTouch --optimize-apply

# Apply one individual step (1..8)
/Applications/Tweink.app/Contents/MacOS/DasungTouch --optimize-step=1

# Toggle target-display GPU dithering only
/Applications/Tweink.app/Contents/MacOS/DasungTouch --optimize-dither-off
/Applications/Tweink.app/Contents/MacOS/DasungTouch --optimize-dither-on

# Restore your exact pre-optimization Mac settings anytime
/Applications/Tweink.app/Contents/MacOS/DasungTouch --optimize-revert
```

*(If running from a source checkout, `./dasung-optimize.sh [status|apply|step <1..8>|dither-off|dither-on|revert]` wraps the commands above. Backup file location: `~/.config/dasung-touch/optimizer-backup.json`. Repeating `apply` never overwrites your initial backup.)*

---

## The 12 Optimization Steps Explained

### Part A — Automated Steps (1–8, backed up & reversible)

#### Step 1 · Disable GPU Temporal Dithering on Target Display (`enableDither = false`)
- **Why it helps:** Apple Silicon Macs run 60Hz temporal dithering (`IOMobileFramebuffer`) to fake extra color bit depth. E-Ink microcapsules try to chase those alternating sub-frames, creating constant static shimmer and faster ghost buildup.
- **What `tweink` changes:** Sets `enableDither = false` and `uniformity2D = false` **only** on the `IOMobileFramebuffer` belonging to your target external/E-Ink display (leaving your MacBook Retina / Studio Display untouched).
- **Note:** macOS resets framebuffer properties on reboot/sleep/replug; keeping **Disable GPU Dithering (Target Display)** enabled in `tweink` re-applies it automatically.

#### Step 2 · Disable Font Smoothing (`AppleFontSmoothing = 0`)
- **Why it helps:** Font smoothing thickens glyph edges with gray anti-aliased fringes that look fuzzy on E-Ink. Setting it to `0` keeps letterforms sharp.
- **Note:** Re-open running apps (or log out/in) to see sharper text everywhere.

#### Step 3 · Disable Window Open & Resize Animations
- **Why it helps:** Window zoom/fade animations render dozens of intermediate translucent gray frames across the screen.
- **What changes:** `NSAutomaticWindowAnimationsEnabled = false` and `NSWindowResizeTime = 0.001`.

#### Step 4 · Disable Smooth Scroll Animation
- **Why it helps:** Eased scroll deceleration draws shifting intermediate frames; snapping jumps directly keeps text crisp while skimming.
- **What changes:** `NSScrollAnimationEnabled = false`.

#### Step 5 · Snap Dock & Mission Control Animations
- **Why it helps:** Eliminates slow Dock slide, Genie warp, and full-screen Mission Control swooshes that smear ghosts across the entire screen.
- **What changes:** `com.apple.dock` `expose-animation-duration = 0`, `autohide-time-modifier = 0`, `mineffect = scale` (followed by `killall Dock`).

#### Step 6 · Always Show Scrollbars
- **Why it helps:** Scrollbars that constantly fade in and out leave vertical ghost lines and are harder to grab with a finger.
- **What changes:** `AppleShowScrollBars = Always`.

#### Step 7 · Set Pure White (`#FFFFFF`) Wallpaper on Target Display Only
- **Why it helps:** Textured/colorful wallpapers turn into noisy stippled gray on E-Ink and ghost behind transparent/floating windows.
- **What changes:** Generates a solid `#FFFFFF` PNG and applies it **exclusively** to your target external/E-Ink display (`NSScreen`), keeping your MacBook wallpaper untouched.

#### Step 8 · Use Light Appearance
- **Why it helps:** Dark mode (white text on black) holds strong E-Ink ghosting and feels dim under ambient light compared to black text on white paper.
- **What changes:** Switches system appearance to Light mode (`AppleInterfaceStyle` cleared).

---

### Part B — Guided macOS & Hardware Steps (9–12)

macOS protects several Accessibility and Display hardware settings from background writes, so `tweink` audits them in `--optimize-status` and gives you 1-click links in **E-Ink Optimizer ▸** and the **Optimizer** tab:

#### Step 9 · Turn ON Increase Contrast, Reduce Transparency & Reduce Motion
- **Open:** `E-Ink Optimizer ▸ Open Accessibility Display (Contrast / Transparency / Motion)…` (**System Settings → Accessibility → Display**)
- **Turn ON:**
  1. **Increase contrast** — replaces invisible light-gray borders with crisp black/dark outlines around inputs, tabs, and buttons.
  2. **Reduce transparency** — eliminates frosted/blurred glass backgrounds in sidebars, Spotlight, Control Center, and menus (huge E-Ink readability boost).
  3. **Reduce motion** — turns Spaces switches and fullscreen transitions into clean cross-fades instead of sliding half the desktop across E-Ink.

#### Step 10 · Boost Display Contrast Slider (+10–20%) & Enlarge Cursor
- **Open:** **System Settings → Accessibility → Display** & **Pointer**
- **Adjust:**
  1. Nudge **Display contrast** slightly up (**~10–20%** — enough to push faint gray card backgrounds into pure `#FFFFFF` white without crushing mid-tone icons).
  2. In **Accessibility → Pointer**, bump **Pointer size** slightly (~1.5×–2×) so the cursor never gets lost on E-Ink during fast mouse moves.

#### Step 11 · Turn OFF True Tone, Night Shift & Auto-Brightness
- **Open:** `E-Ink Optimizer ▸ Open Display Settings (True Tone / Night Shift / Scaling)…` (**System Settings → Displays**)
- **Turn OFF:**
  1. **True Tone** (warms white point dynamically, reducing effective monochrome dynamic range).
  2. **Night Shift** (shifts colors warm at night, turning pure white `#FFFFFF` into a stippled dithered gray on E-Ink!).
  3. **Automatically adjust brightness**.

#### Step 12 · Target Display Scaling & Hardware Mode / Contrast / Ghost-Clear Tuning
- **Resolution / Scaling (System Settings → Displays → your E-Ink display):**
  - Native resolution (e.g. **1872 × 1404** on Paperlike 103) gives maximum workspace.
  - **1344 × 1008 (HiDPI)** or **936 × 702 (2× integer HiDPI)** gives significantly larger, ultra-crisp text and easier finger touch targets on a 10.3" screen.
- **Hardware Panel Controls (in `tweink` or physical buttons on the monitor):**
  - **Mode:** Use **Text** (or **Auto**) for coding, reading, and writing; switch to **Image** for rich graphics or **Active** only when watching video or fast scrolling.
  - **Hardware Contrast:** Raise contrast in **Text** / **Auto** mode for deep blacks, lower slightly in **Image** mode if photos look harsh.
  - **Clear Ghosting (`Hardware clear` / `C`):** Trigger whenever needed after heavy scrolling or dark windows.
  - **Frontlight:** Turn off completely in bright daylight for crispest paper contrast; blend warm/cool gently at night.
