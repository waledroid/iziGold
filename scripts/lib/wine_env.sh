#!/usr/bin/env bash
# Shared WineHQ & MT5 path/process detection library for iziGold VPS scripts.
# Sourced by scripts/vps-launch.sh, scripts/vps-install.sh, and scripts/stop-mt5.sh.

detect_wine_bin() {
  local cand
  for cand in \
    /opt/wine-stable/bin/wine \
    /opt/wine-devel/bin/wine \
    /opt/wine-staging/bin/wine \
    "$(command -v wine 2>/dev/null || true)" \
    /usr/bin/wine; do
    if [[ -n "$cand" && -x "$cand" ]]; then
      printf '%s' "$cand"
      return 0
    fi
  done
  return 1
}

detect_wineserver_bin() {
  local cand
  for cand in \
    /opt/wine-stable/bin/wineserver \
    /opt/wine-devel/bin/wineserver \
    /opt/wine-staging/bin/wineserver \
    "$(command -v wineserver 2>/dev/null || true)" \
    /usr/lib/*/wine/wineserver; do
    if [[ -n "$cand" && -x "$cand" ]]; then
      printf '%s' "$cand"
      return 0
    fi
  done
  return 1
}

detect_wine_major() {
  local wb ver
  wb="$(detect_wine_bin 2>/dev/null || true)"
  [[ -n "$wb" ]] || return 1
  ver="$("$wb" --version 2>/dev/null || true)"
  printf '%s' "$ver" | sed -nE 's/^wine-([0-9]+)\..*/\1/p'
}

detect_mt5_exe() {
  local prefix="${1:-${WINEPREFIX:-$HOME/.mt5}}"
  local cand
  for cand in \
    "$prefix/drive_c/Program Files/MetaTrader 5/terminal64.exe" \
    "$prefix/drive_c/Program Files/MetaTrader 5 Terminal/terminal64.exe" \
    "$prefix/drive_c/Program Files/"*"/terminal64.exe"; do
    if [[ -f "$cand" ]]; then
      printf '%s' "$cand"
      return 0
    fi
  done
  return 1
}

detect_wine_python() {
  local prefix="${1:-${WINEPREFIX:-$HOME/.mt5}}"
  local cand
  for cand in \
    "$prefix/drive_c/Program Files/Python312/python.exe" \
    "$prefix/drive_c/Program Files/Python311/python.exe" \
    "$prefix/drive_c/Program Files/Python"*"/python.exe"; do
    if [[ -f "$cand" ]]; then
      printf '%s' "$cand"
      return 0
    fi
  done
  return 1
}

ensure_clean_wineserver() {
  # If Wine was upgraded (e.g. Ubuntu wine 10.0 -> WineHQ /opt/wine-stable 11.0),
  # a leftover wineserver from the old binary directory rejects new wine clients.
  local wine_bin="$1"
  local expected_dir
  expected_dir="$(dirname "$(readlink -f "$wine_bin" 2>/dev/null || echo "$wine_bin")")"
  local ws_pid ws_exe
  for ws_pid in $(pgrep -u "$(id -u)" -x wineserver 2>/dev/null || true); do
    ws_exe="$(readlink -f "/proc/$ws_pid/exe" 2>/dev/null || true)"
    if [[ -n "$ws_exe" && "$(dirname "$ws_exe")" != "$expected_dir" ]]; then
      echo "Stopping mismatched wineserver (PID $ws_pid: $ws_exe; expected dir: $expected_dir)..."
      kill "$ws_pid" 2>/dev/null || true
      sleep 1
      kill -9 "$ws_pid" 2>/dev/null || true
    fi
  done
}
