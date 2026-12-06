#!/usr/bin/env bash
# Gracefully stop MT5 under Wine so terminal settings (WebRequest allowlist, charts) persist.
set -euo pipefail

WINEPREFIX="${WINEPREFIX:-$HOME/.mt5}"
export WINEPREFIX

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/wine_env.sh
source "$SCRIPT_DIR/lib/wine_env.sh"

WINE_BIN="$(detect_wine_bin 2>/dev/null || true)"
WINESERVER="$(detect_wineserver_bin 2>/dev/null || true)"

if pgrep -af "terminal64.exe" >/dev/null 2>&1; then
    echo "Sending graceful close to MT5..."
    if [ -n "$WINE_BIN" ]; then
        "$WINE_BIN" "$WINEPREFIX/drive_c/windows/system32/taskkill.exe" /IM terminal64.exe >/dev/null 2>&1 || true
    fi
    # MT5 under Wine routinely needs >10 s to shut down while it flushes its
    # config; force-killing too early can truncate Config/settings.ini (which
    # holds the WebRequest allowlist). Give it 30 s before the last resort.
    for _ in {1..30}; do
        if ! pgrep -af "terminal64.exe" >/dev/null 2>&1; then
            echo "MT5 exited cleanly. Settings (including WebRequest allowlist) persisted to disk."
            exit 0
        fi
        sleep 1
    done
    echo "Warning: MT5 did not exit after 30 seconds. Force stopping wineserver..."
    if [ -n "$WINESERVER" ]; then "$WINESERVER" -k || true; else echo "wineserver not found; MT5 may still be running" >&2; fi
else
    echo "MT5 is not running."
fi

