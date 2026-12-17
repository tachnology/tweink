#!/usr/bin/env bash
set -euo pipefail

GUI_DOMAIN="gui/$(id -u)"
PLIST_DEST="$HOME/Library/LaunchAgents/local.dasungtouch.agent.plist"

launchctl bootout "$GUI_DOMAIN/local.dasungtouch.agent" 2>/dev/null || true
pkill -u "$(id -u)" -x DasungTouch 2>/dev/null || true
rm -f "$PLIST_DEST"
rm -rf "/Applications/Tweink.app" "/Applications/DasungTouch.app"

echo "Uninstalled /Applications/Tweink.app (and legacy DasungTouch.app) and local.dasungtouch.agent"
echo "If you enabled Start at Login inside the app, remove tweink from System Settings -> General -> Login Items."
echo "Config remains at ~/.config/dasung-touch/config.json if you wish to remove it."
