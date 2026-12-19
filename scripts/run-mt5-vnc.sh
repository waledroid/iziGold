#!/usr/bin/env bash
set -euo pipefail
export DISPLAY=:99
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Run tiny openbox WM so MT5 fits 1920x1080 cleanly with proper titlebar/buttons
if ! pgrep -x openbox >/dev/null 2>&1; then
  openbox >/dev/null 2>&1 &
  sleep 1
fi
x11vnc -display :99 -localhost -rfbport 5900 -forever -shared -nopw -noxdamage -q &
VNC_PID=$!
python3 "$SCRIPT_DIR/vnc_unstick_guard.py" &
GUARD_PID=$!
trap 'kill "$VNC_PID" "$GUARD_PID" 2>/dev/null || true' EXIT INT TERM
exec websockify --web /usr/share/novnc 127.0.0.1:6080 127.0.0.1:5900
