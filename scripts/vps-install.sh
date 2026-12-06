#!/usr/bin/env bash
set -euo pipefail

# Idempotent native Linux VPS installer for iziGold (vps branch).
# Sets up Python venv, service/.env, copies XauAssistant into Wine MT5, and
# installs systemd units under /etc/systemd/system/ (skipped with --no-systemd).

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
USER_NAME="${SUDO_USER:-$USER}"
WINEPREFIX="${WINEPREFIX:-$HOME/.mt5}"
INSTALL_SYSTEMD=1

for arg in "$@"; do
  case "$arg" in
    --no-systemd) INSTALL_SYSTEMD=0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

echo "==> [1/4] Python virtual environment ($ROOT/service/.venv)"
if [[ ! -d "$ROOT/service/.venv" ]]; then
  python3 -m venv "$ROOT/service/.venv"
fi
"$ROOT/service/.venv/bin/pip" install --upgrade pip >/dev/null
"$ROOT/service/.venv/bin/pip" install -r "$ROOT/service/requirements.txt"

echo "==> [2/4] Service configuration ($ROOT/service/.env)"
if [[ ! -f "$ROOT/service/.env" ]]; then
  cp "$ROOT/service/.env.example" "$ROOT/service/.env"
  chmod 600 "$ROOT/service/.env"
  echo "    Created $ROOT/service/.env from .env.example"
fi

# Generate FEED_KEY if still blank
if grep -qE '^FEED_KEY=$' "$ROOT/service/.env"; then
  KEY="$("$ROOT/service/.venv/bin/python" -c 'import secrets; print(secrets.token_urlsafe(24))')"
  sed -i "s|^FEED_KEY=$|FEED_KEY=$KEY|" "$ROOT/service/.env"
  echo "    Generated FEED_KEY in service/.env"
fi

echo "==> [3/4] Detecting Wine MT5 prefix ($WINEPREFIX)"
MT5_EXE=""
for cand in \
  "$WINEPREFIX/drive_c/Program Files/MetaTrader 5/terminal64.exe" \
  "$WINEPREFIX/drive_c/Program Files/MetaTrader 5 Terminal/terminal64.exe" \
  "$WINEPREFIX/drive_c/Program Files/"*"/terminal64.exe"; do
  if [[ -f "$cand" ]]; then
    MT5_EXE="$cand"
    break
  fi
done

WINE_PYTHON=""
for pycand in \
  "$WINEPREFIX/drive_c/Program Files/Python312/python.exe" \
  "$WINEPREFIX/drive_c/Program Files/Python311/python.exe" \
  "$WINEPREFIX/drive_c/Program Files/Python"*"/python.exe"; do
  if [[ -f "$pycand" ]]; then
    WINE_PYTHON="$pycand"
    break
  fi
done

if [[ -n "$MT5_EXE" ]]; then
  MT5_DIR="$(dirname "$MT5_EXE")"
  echo "    Found MT5: $MT5_EXE"
  if [[ -d "$MT5_DIR/MQL5" ]]; then
    mkdir -p "$MT5_DIR/MQL5/Experts" "$MT5_DIR/MQL5/Include" "$MT5_DIR/MQL5/Scripts" "$MT5_DIR/MQL5/Profiles/Templates"
    cp -f "$ROOT/mt5/Experts/XauAssistant.ex5" "$MT5_DIR/MQL5/Experts/"
    cp -f "$ROOT/mt5/Experts/XauAssistant.mq5" "$MT5_DIR/MQL5/Experts/"
    cp -rf "$ROOT/mt5/Include/XauAssistant" "$MT5_DIR/MQL5/Include/"
    cp -f "$ROOT/mt5/Scripts/XauMaintenance.mq5" "$MT5_DIR/MQL5/Scripts/"
    cp -f "$ROOT/mt5/Templates/XauAssistant.tpl" "$MT5_DIR/MQL5/Profiles/Templates/" 2>/dev/null || true
    echo "    Copied XauAssistant EA, includes, scripts, and template into $MT5_DIR/MQL5"
  fi
  # Snapshot the known-good MT5 binary right away for instant rollback
  WINEPREFIX="$WINEPREFIX" bash "$ROOT/scripts/vps-launch.sh" snapshot-mt5 || true
else
  MT5_EXE="$WINEPREFIX/drive_c/Program Files/MetaTrader 5/terminal64.exe"
  echo "    WARNING: MT5 not yet installed in $WINEPREFIX (placeholder path written to systemd unit)"
fi

# Verify WineHQ 11+ (Ubuntu repackaged wine 10.0 fails MT5 build 6380+ anti-debug check)
WINE_BIN=""
for _wc in /opt/wine-stable/bin/wine /opt/wine-devel/bin/wine /opt/wine-staging/bin/wine "$(command -v wine 2>/dev/null || true)" /usr/bin/wine; do
  if [[ -n "$_wc" && -x "$_wc" ]]; then
    WINE_BIN="$_wc"
    break
  fi
done
if [[ -n "$WINE_BIN" ]]; then
  WINE_VER="$("$WINE_BIN" --version 2>/dev/null || echo unknown)"
  echo "    Detected Wine: $WINE_VER ($WINE_BIN)"
  WINE_MAJOR="$(printf '%s' "$WINE_VER" | sed -nE 's/^wine-([0-9]+)\..*/\1/p')"
  if [[ -n "$WINE_MAJOR" && "$WINE_MAJOR" -lt 11 ]]; then
    echo "    WARNING: Wine < 11 ($WINE_VER) fails newer MT5 builds (e.g. build 6380 anti-debug dialog)." >&2
    echo "    Install official WineHQ stable (11+): https://wiki.winehq.org/Ubuntu" >&2
  fi
else
  echo "    WARNING: Wine not found. Install official winehq-stable (11+) before starting MT5." >&2
fi

if [[ -z "$WINE_PYTHON" ]]; then
  WINE_PYTHON="$WINEPREFIX/drive_c/Program Files/Python312/python.exe"
  echo "    WARNING: Windows Python not found in $WINEPREFIX (required only for izigold-feed.service)"
fi

echo "==> [4/4] Installing systemd service units"
if [[ "$INSTALL_SYSTEMD" -eq 1 ]]; then
  MT5_INI_WIN="Z:$(printf '%s' "$ROOT/scripts/mt5-start.ini" | tr '/' '\\')"
  FEED_SCRIPT_WIN="Z:$(printf '%s' "$ROOT/bridge/mt5_feed.py" | tr '/' '\\')"
  MT5_INI_WIN_SED="${MT5_INI_WIN//\\/\\\\}"
  FEED_SCRIPT_WIN_SED="${FEED_SCRIPT_WIN//\\/\\\\}"
  OUT_DIR="/etc/systemd/system"
  for unit in "$ROOT"/deploy/systemd/*.service; do
    name="$(basename "$unit")"
    rendered="$(sed \
      -e "s|@USER@|$USER_NAME|g" \
      -e "s|@REPO@|$ROOT|g" \
      -e "s|@WINEPREFIX@|$WINEPREFIX|g" \
      -e "s|@MT5_EXE@|$MT5_EXE|g" \
      -e "s|@MT5_INI_WIN@|$MT5_INI_WIN_SED|g" \
      -e "s|@WINE_PYTHON@|$WINE_PYTHON|g" \
      -e "s|@FEED_SCRIPT_WIN@|$FEED_SCRIPT_WIN_SED|g" \
      "$unit")"
    if [[ -w "$OUT_DIR" ]]; then
      printf '%s\n' "$rendered" > "$OUT_DIR/$name"
    else
      printf '%s\n' "$rendered" | sudo tee "$OUT_DIR/$name" >/dev/null
    fi
    echo "    Installed $OUT_DIR/$name"
  done
  if [[ -w "$OUT_DIR" ]]; then
    systemctl daemon-reload
  else
    sudo systemctl daemon-reload
  fi

  # Pin WineHQ packages against unattended VPS apt upgrades so MT5 never breaks mid-week
  if command -v apt-mark >/dev/null 2>&1; then
    WINE_PKGS=()
    for _pkg in winehq-stable wine-stable wine-stable-amd64 wine-stable-i386; do
      if dpkg -s "$_pkg" >/dev/null 2>&1; then
        WINE_PKGS+=("$_pkg")
      fi
    done
    if [[ ${#WINE_PKGS[@]} -gt 0 ]]; then
      if [[ $EUID -eq 0 ]]; then
        apt-mark hold "${WINE_PKGS[@]}" >/dev/null && echo "    Pinned Wine packages with apt-mark hold: ${WINE_PKGS[*]}"
      else
        sudo apt-mark hold "${WINE_PKGS[@]}" >/dev/null && echo "    Pinned Wine packages with apt-mark hold: ${WINE_PKGS[*]}"
      fi
    fi
    if [[ -d /etc/apt/apt.conf.d ]]; then
      APT_BLACKLIST_CONTENT='// Managed by iziGold vps-install.sh — prevent unattended-upgrades from bumping Wine mid-week
Unattended-Upgrade::Package-Blacklist {
    "wine";
    "winehq-";
    "wine-stable";
};
'
      if [[ -w /etc/apt/apt.conf.d ]]; then
        printf '%s' "$APT_BLACKLIST_CONTENT" > /etc/apt/apt.conf.d/99-izigold-hold-wine
      else
        printf '%s' "$APT_BLACKLIST_CONTENT" | sudo tee /etc/apt/apt.conf.d/99-izigold-hold-wine >/dev/null
      fi
      echo "    Blocked unattended-upgrades on wine* (/etc/apt/apt.conf.d/99-izigold-hold-wine)"
    fi
  fi
else
  echo "    Skipped (--no-systemd)"
fi

cat <<EOF

Done! Next steps:
  1. Edit $ROOT/service/.env (set TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID, MINIAPP_PUBLIC_URL)
  2. Enable & start core services:
       sudo systemctl enable --now izigold-xvfb izigold-main izigold-miniapp izigold-relay izigold-mt5 izigold-feed
  3. (Optional) Start Cloudflare Tunnel for Mini-App HTTPS:
       sudo systemctl enable --now izigold-tunnel
EOF
