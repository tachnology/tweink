#!/usr/bin/env bash
# Package dist/Tweink-1.2.0-universal.dmg with universal (arm64 + x86_64) Tweink.app,
# verify lipo arches, verify codesign both before and after mounting the DMG read-only.
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="1.2.0"
DMG_PATH="dist/Tweink-${VERSION}-universal.dmg"
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tweink-dmg-stage.XXXXXX")"
MOUNT_DIR=""

cleanup() {
    if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
        hdiutil detach "$MOUNT_DIR" -quiet || true
    fi
    rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

SIGN_ARGS=()
for arg in "$@"; do
    case "$arg" in
        --sign-identity=*) SIGN_ARGS+=("$arg") ;;
        *)
            echo "Usage: ./scripts/build-dmg.sh [--sign-identity=\"Developer ID ...\"]" >&2
            exit 2
            ;;
    esac
done

./build.sh --arch=universal ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"}

BIN="dist/Tweink.app/Contents/MacOS/DasungTouch"
ARCHES="$(lipo -info "$BIN")"
echo "Binary architectures: $ARCHES"
if [[ "$ARCHES" != *"arm64"* || "$ARCHES" != *"x86_64"* ]]; then
    echo "ERROR: Expected universal arm64 + x86_64 binary, got: $ARCHES" >&2
    exit 1
fi

codesign --verify --verbose=2 dist/Tweink.app

ditto dist/Tweink.app "$STAGE_DIR/Tweink.app"
ln -s /Applications "$STAGE_DIR/Applications"
cat > "$STAGE_DIR/INSTALL.txt" <<'TXT'
tweink (tweak eink) v1.2.0 — Open Core Universal E-Ink & Touch Driver for macOS

1. Drag Tweink.app into the Applications shortcut.
2. Open Tweink from Applications.
   First launch (ad-hoc signed): if macOS Gatekeeper blocks it, open
   System Settings -> Privacy & Security -> Open Anyway, or run in Terminal:
     xattr -dr com.apple.quarantine /Applications/Tweink.app
3. Grant Input Monitoring + Accessibility in System Settings -> Privacy & Security,
   then quit (Quit tweink) and reopen Tweink.
4. Pair & calibrate your USB-C touchscreen, control DASUNG CH340 or Boox Mira HID panels,
   and apply the 12-step macOS E-Ink Optimizer (with one-click backup & restore).

Unofficial open-source MIT software. Not affiliated with DASUNG, BOOX, Bigme, or Modos.
TXT

rm -f "$DMG_PATH"
hdiutil create \
    -volname "tweink ${VERSION}" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

MOUNT_OUT="$(hdiutil attach "$DMG_PATH" -nobrowse -readonly)"
MOUNT_DIR="$(echo "$MOUNT_OUT" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')"
if [[ -z "$MOUNT_DIR" || ! -d "$MOUNT_DIR/Tweink.app" ]]; then
    echo "ERROR: Mounted DMG did not contain Tweink.app" >&2
    exit 1
fi

codesign --verify --verbose=2 "$MOUNT_DIR/Tweink.app"
hdiutil detach "$MOUNT_DIR" -quiet
MOUNT_DIR=""

echo "Created and verified $DMG_PATH"
ls -lh "$DMG_PATH"
