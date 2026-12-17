#!/usr/bin/env bash
# Opt-in installer: copies dist/Tweink.app to /Applications and loads user LaunchAgent.
set -euo pipefail

cd "$(dirname "$0")"

if [[ ! -d "dist/Tweink.app" ]]; then
    ./build.sh
fi

DEST_APP="/Applications/Tweink.app"
PLIST_DEST="$HOME/Library/LaunchAgents/local.dasungtouch.agent.plist"
GUI_DOMAIN="gui/$(id -u)"

launchctl bootout "$GUI_DOMAIN/local.dasungtouch.agent" 2>/dev/null || true
pkill -u "$(id -u)" -x DasungTouch 2>/dev/null || true

rm -rf "/Applications/DasungTouch.app" "$DEST_APP"
ditto "dist/Tweink.app" "$DEST_APP"

mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST_DEST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>local.dasungtouch.agent</string>
    <key>ProgramArguments</key>
    <array>
        <string>$DEST_APP/Contents/MacOS/DasungTouch</string>
        <string>--background</string>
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

launchctl bootstrap "$GUI_DOMAIN" "$PLIST_DEST"
echo "Installed $DEST_APP and started local.dasungtouch.agent"
echo "Grant Input Monitoring + Accessibility in System Settings -> Privacy & Security if prompted."