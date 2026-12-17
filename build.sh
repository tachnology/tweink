#!/usr/bin/env bash
# Build dist/Tweink.app.
# By default signs with a strict ad-hoc cdhash requirement (safe for TCC).
# Pass --sign-identity="Developer ID Application: ..." for notarized releases.
set -euo pipefail

cd "$(dirname "$0")"

ARCH="$(uname -m)"
SIGN_IDENTITY="-"
DEV_UNSAFE_TCC=0
for arg in "$@"; do
    case "$arg" in
        --arch=*) ARCH="${arg#--arch=}" ;;
        --sign-identity=*) SIGN_IDENTITY="${arg#--sign-identity=}" ;;
        --dev-unsafe-tcc) DEV_UNSAFE_TCC=1 ;;
        *)
            echo "Usage: ./build.sh [--arch=arm64|x86_64|universal] [--sign-identity=\"Developer ID ...\"] [--dev-unsafe-tcc]" >&2
            exit 2
            ;;
    esac
done

case "$ARCH" in
    arm64|x86_64) ARCHS="$ARCH" ;;
    universal) ARCHS="arm64 x86_64" ;;
    *)
        echo "Unsupported architecture '$ARCH': use arm64, x86_64, or universal" >&2
        exit 2
        ;;
esac

APP="dist/Tweink.app"
rm -rf "$APP" dist/DasungTouch.app dist/dasung-touch dist/tweink
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/tweink-ui" "$APP/Contents/Library/LaunchAgents"

TMP_ARCH_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tweink-arch.XXXXXX")"
trap 'rm -rf "$TMP_ARCH_DIR"' EXIT

BINARIES=()
for a in $ARCHS; do
    swift build -c release --arch "$a" --product DasungTouch
    BIN_PATH="$(swift build -c release --arch "$a" --show-bin-path)/DasungTouch"
    STAGED_BIN="$TMP_ARCH_DIR/DasungTouch-$a"
    cp "$BIN_PATH" "$STAGED_BIN"
    BINARIES+=("$STAGED_BIN")
done

if [[ "${#BINARIES[@]}" -gt 1 ]]; then
    lipo -create -output "$APP/Contents/MacOS/DasungTouch" "${BINARIES[@]}"
else
    cp "${BINARIES[0]}" "$APP/Contents/MacOS/DasungTouch"
fi
chmod +x "$APP/Contents/MacOS/DasungTouch"

cp "Resources/tweink-ui/index.html" "$APP/Contents/Resources/tweink-ui/index.html"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>local.dasungtouch</string>
    <key>CFBundleName</key>
    <string>tweink</string>
    <key>CFBundleDisplayName</key>
    <string>tweink</string>
    <key>CFBundleExecutable</key>
    <string>DasungTouch</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.2.0</string>
    <key>CFBundleVersion</key>
    <string>1.2.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
PLIST

echo -n "APPL????" > "$APP/Contents/PkgInfo"

cat > "$APP/Contents/Library/LaunchAgents/local.dasungtouch.agent.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>local.dasungtouch.agent</string>
    <key>BundleProgram</key>
    <string>Contents/MacOS/DasungTouch</string>
    <key>ProgramArguments</key>
    <array>
        <string>Contents/MacOS/DasungTouch</string>
        <string>--background</string>
    </array>
    <key>AssociatedBundleIdentifiers</key>
    <array>
        <string>local.dasungtouch</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ThrottleInterval</key>
    <integer>5</integer>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
</dict>
</plist>
PLIST

if [[ "$SIGN_IDENTITY" != "-" ]]; then
    codesign --force --options runtime --timestamp \
        --sign "$SIGN_IDENTITY" \
        --identifier local.dasungtouch \
        "$APP"
elif [[ "$DEV_UNSAFE_TCC" -eq 1 ]]; then
    echo "WARNING: --dev-unsafe-tcc uses relaxed TCC designated requirement; never distribute this build!" >&2
    codesign --force --sign - \
        --identifier local.dasungtouch \
        --requirements '=designated => identifier "local.dasungtouch"' \
        "$APP"
else
    codesign --force --sign - \
        --identifier local.dasungtouch \
        "$APP"
fi

ln -s "Tweink.app/Contents/MacOS/DasungTouch" "dist/dasung-touch"
ln -s "Tweink.app/Contents/MacOS/DasungTouch" "dist/tweink"
echo "Built $APP ($ARCH)"