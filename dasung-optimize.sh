#!/usr/bin/env bash
# Wrapper script for the 12-step tweink macOS E-Ink Optimizer.
# Usage:
#   ./dasung-optimize.sh [status|apply|revert|step <1..8>|dither-off|dither-on]
set -euo pipefail

cd "$(dirname "$0")"

if [[ -x "/Applications/Tweink.app/Contents/MacOS/DasungTouch" ]]; then
    BIN="/Applications/Tweink.app/Contents/MacOS/DasungTouch"
elif [[ -x "/Applications/DasungTouch.app/Contents/MacOS/DasungTouch" ]]; then
    BIN="/Applications/DasungTouch.app/Contents/MacOS/DasungTouch"
elif [[ -x "dist/Tweink.app/Contents/MacOS/DasungTouch" ]]; then
    BIN="dist/Tweink.app/Contents/MacOS/DasungTouch"
else
    echo "Building Tweink first..." >&2
    ./build.sh
    BIN="dist/Tweink.app/Contents/MacOS/DasungTouch"
fi

CMD="${1:-status}"
case "$CMD" in
    status|audit)
        exec "$BIN" --optimize-status
        ;;
    apply)
        exec "$BIN" --optimize-apply
        ;;
    revert|restore)
        exec "$BIN" --optimize-revert
        ;;
    step)
        if [[ -z "${2:-}" ]]; then
            echo "Usage: ./dasung-optimize.sh step <1..8>" >&2
            exit 2
        fi
        exec "$BIN" --optimize-step="$2"
        ;;
    dither-off)
        exec "$BIN" --optimize-dither-off
        ;;
    dither-on)
        exec "$BIN" --optimize-dither-on
        ;;
    *)
        echo "Usage: ./dasung-optimize.sh [status|apply|revert|step <1..8>|dither-off|dither-on]" >&2
        exit 2
        ;;
esac