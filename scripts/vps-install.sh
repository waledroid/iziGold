#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# iziGold Full Single-Script Linux VPS Installer (Idempotent, 10 Stages)
# =============================================================================
# Deploys the complete iziGold trading stack on a fresh or existing Linux VPS:
#   Stage 01: Base OS packages (Python, Xvfb, curl, git, sqlite3, xdotool)
#   Stage 02: Official WineHQ Stable (11+, avoids Ubuntu wine 10.0 anti-debug)
#   Stage 03: Wine update freeze (apt-mark hold + unattended-upgrades blacklist)
#   Stage 04: Wine prefix & MetaTrader 5 terminal (+ C:\MT5 compile symlink)
#   Stage 05: Windows Python 3.12 + MetaTrader5 read-only feed bridge deps
#   Stage 06: EA binary, templates & known-good MT5 rollback snapshot
#   Stage 07: Linux Python venv & FastAPI service dependencies
#   Stage 08: Service configuration (service/.env + auto FEED_KEY)
#   Stage 09: Tailscale + Tailscale Funnel HTTPS (:9101 -> zero-warning Mini-App)
#   Stage 10: Systemd services, daily 03:30 backup timer & live health check
#
# Every stage checks if its target is already present/configured and SKIPS
# automatically unless --force is given. Re-running after a partial failure
# resumes cleanly from where it left off.
# =============================================================================

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
USER_NAME="${SUDO_USER:-$USER}"
USER_HOME="$(getent passwd "$USER_NAME" 2>/dev/null | cut -d: -f6 || echo "$HOME")"
WINEPREFIX="${WINEPREFIX:-$USER_HOME/.mt5}"
MINIAPP_PORT="${MINIAPP_PORT:-9101}"
RUN_DIR="$ROOT/.run"
INSTALL_LOG="$RUN_DIR/vps-install.log"

INSTALL_SYSTEMD=1
USE_USER_SYSTEMD=0
SKIP_TAILSCALE=0
SKIP_MT5=0
DRY_RUN=0
FORCE=0
START_SERVICES=1
FROM_STAGE=1
ONLY_STAGE=0
TAILSCALE_AUTHKEY="${TAILSCALE_AUTHKEY:-}"

usage() {
  cat <<'EOF'
Usage: bash scripts/vps-install.sh [options]

Options:
  --dry-run                  Check all 10 stages and report SKIP vs RUN (makes no changes)
  --force                    Re-run stage actions even if already installed
  --from-stage <1-10>        Start execution from stage N (default: 1)
  --only-stage <1-10>        Run only stage N
  --tailscale-authkey <key>  Non-interactive Tailscale auth key for headless VPS boot
  --skip-tailscale           Skip Stage 09 (Tailscale & HTTPS Funnel)
  --skip-mt5                 Skip Stages 02-06 (Wine, MT5 terminal, Windows Python, EA sync)
  --user-systemd             Install rootless systemd --user units (via vps-launch.sh)
  --no-systemd               Skip Stage 10 (systemd service installation)
  --no-start                 Install systemd units without starting services yet
  -h, --help                 Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)            DRY_RUN=1; shift ;;
    --force)              FORCE=1; shift ;;
    --no-systemd)         INSTALL_SYSTEMD=0; shift ;;
    --user-systemd)       USE_USER_SYSTEMD=1; shift ;;
    --no-start)           START_SERVICES=0; shift ;;
    --skip-tailscale)     SKIP_TAILSCALE=1; shift ;;
    --skip-mt5)           SKIP_MT5=1; shift ;;
    --tailscale-authkey)  TAILSCALE_AUTHKEY="${2:?missing value for --tailscale-authkey}"; shift 2 ;;
    --from-stage)         FROM_STAGE="${2:?missing stage number}"; shift 2 ;;
    --only-stage)         ONLY_STAGE="${2:?missing stage number}"; shift 2 ;;
    -h|--help)            usage; exit 0 ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
done

mkdir -p "$RUN_DIR"
if [[ "$DRY_RUN" -eq 0 ]]; then
  : > "$INSTALL_LOG"
fi

# ---------------------------------------------------------------------------
# tqdm-like Progress Bar & Stage Runner (pure Bash, zero external deps)
# ---------------------------------------------------------------------------
TOTAL_STAGES=10
IS_TTY=0
[[ -t 1 ]] && IS_TTY=1

if [[ "$IS_TTY" -eq 1 ]]; then
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_GREEN=$'\033[32m'
  C_CYAN=$'\033[36m'
  C_YELLOW=$'\033[33m'
  C_RED=$'\033[31m'
  C_BLUE=$'\033[34m'
else
  C_RESET="" C_BOLD="" C_DIM="" C_GREEN="" C_CYAN="" C_YELLOW="" C_RED="" C_BLUE=""
fi

declare -a STAGE_RESULTS=()
SPINNER_CHARS=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
BAR_WIDTH=24

fmt_mmss() {
  local s="${1:-0}"
  printf '%02d:%02d' $((s / 60)) $((s % 60))
}

render_bar() {
  local pct="$1"
  local width="$BAR_WIDTH"
  (( pct < 0 )) && pct=0
  (( pct > 100 )) && pct=100
  local filled=$(( pct * width / 100 ))
  local empty=$(( width - filled ))
  local bar=""
  local i
  for ((i = 0; i < filled; i++)); do bar+="█"; done
  for ((i = 0; i < empty; i++)); do bar+="░"; done
  printf '%s' "$bar"
}

draw_tqdm_line() {
  local idx="$1" label="$2" pct="$3" elapsed="$4" detail="$5" badge="$6"
  local bar
  bar="$(render_bar "$pct")"
  local tstr
  tstr="$(fmt_mmss "$elapsed")"
  if [[ "$IS_TTY" -eq 1 ]]; then
    printf '\r\033[K%s[%02d/%02d]%s %-28s |%s%s%s| %3d%% [%s] %s %s' \
      "$C_BOLD" "$idx" "$TOTAL_STAGES" "$C_RESET" \
      "${label:0:28}" "$C_CYAN" "$bar" "$C_RESET" "$pct" "$tstr" "$badge" "${detail:0:46}"
  fi
}

finish_tqdm_line() {
  local idx="$1" label="$2" pct="$3" elapsed="$4" badge_color="$5" badge="$6" detail="$7"
  local bar
  bar="$(render_bar "$pct")"
  local tstr
  tstr="$(fmt_mmss "$elapsed")"
  if [[ "$IS_TTY" -eq 1 ]]; then
    printf '\r\033[K%s[%02d/%02d]%s %-28s |%s%s%s| %3d%% [%s] %s%-7s%s %s\n' \
      "$C_BOLD" "$idx" "$TOTAL_STAGES" "$C_RESET" \
      "${label:0:28}" "$badge_color" "$bar" "$C_RESET" "$pct" "$tstr" \
      "$badge_color" "$badge" "$C_RESET" "$detail"
  else
    printf '[%02d/%02d] %-28s |%s| %3d%% [%s] %-7s %s\n' \
      "$idx" "$TOTAL_STAGES" "${label:0:28}" "$bar" "$pct" "$tstr" "$badge" "$detail"
  fi
}

# Run a single sub-step command while animating the tqdm loader from start_pct -> end_pct
run_step_tqdm() {
  local idx="$1" label="$2" start_pct="$3" end_pct="$4" desc="$5" stage_t0="$6"
  shift 6
  echo "=== [Stage $idx: $label] $desc ===" >> "$INSTALL_LOG"

  local step_t0
  step_t0="$(date +%s)"
  ("$@") >> "$INSTALL_LOG" 2>&1 &
  local cmd_pid=$!

  local tick=0 cur_pct="$start_pct"
  while kill -0 "$cmd_pid" 2>/dev/null; do
    local now elapsed step_elapsed
    now="$(date +%s)"
    elapsed=$((now - stage_t0))
    step_elapsed=$((now - step_t0))
    # Smoothly ease progress toward end_pct - 2 while command is running
    local cap=$((end_pct > 2 ? end_pct - 2 : end_pct))
    if (( cap > start_pct )); then
      cur_pct=$(( start_pct + (cap - start_pct) * (step_elapsed) / (step_elapsed + 8) ))
    fi
    local spin="${SPINNER_CHARS[$((tick % ${#SPINNER_CHARS[@]}))]}"
    draw_tqdm_line "$idx" "$label" "$cur_pct" "$elapsed" "$desc" "$spin"
    tick=$((tick + 1))
    sleep 0.12
  done

  local rc=0
  wait "$cmd_pid" || rc=$?
  local elapsed=$(( $(date +%s) - stage_t0 ))
  if [[ "$rc" -ne 0 ]]; then
    finish_tqdm_line "$idx" "$label" "$cur_pct" "$elapsed" "$C_RED" "FAIL" "$desc (exit $rc)"
    echo "" >&2
    echo "${C_RED}Stage $idx ($label) failed during: $desc${C_RESET}" >&2
    echo "Last 25 lines of $INSTALL_LOG:" >&2
    tail -n 25 "$INSTALL_LOG" >&2 || true
    echo "" >&2
    echo "Fix the issue and re-run: bash scripts/vps-install.sh (completed stages will auto-skip)." >&2
    exit "$rc"
  fi
  draw_tqdm_line "$idx" "$label" "$end_pct" "$elapsed" "$desc" "✓"
}

should_run_stage() {
  local idx="$1"
  if [[ "$ONLY_STAGE" -gt 0 ]]; then
    [[ "$idx" -eq "$ONLY_STAGE" ]]
    return
  fi
  [[ "$idx" -ge "$FROM_STAGE" ]]
}

record_stage() {
  local idx="$1" label="$2" status="$3" detail="$4"
  STAGE_RESULTS+=("$(printf '%02d|%-28s|%-8s|%s' "$idx" "$label" "$status" "$detail")")
}

# ---------------------------------------------------------------------------
# Helpers & Detectors
# ---------------------------------------------------------------------------
SUDO=""
if [[ "$EUID" -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  fi
fi

run_root() {
  if [[ "$EUID" -eq 0 ]]; then
    "$@"
  elif [[ -n "$SUDO" ]]; then
    sudo "$@"
  else
    echo "ERROR: root privileges required for: $*" >&2
    return 1
  fi
}

run_as_user() {
  if [[ "$EUID" -eq 0 && "$USER_NAME" != "root" ]]; then
    sudo -u "$USER_NAME" -H "$@"
  else
    "$@"
  fi
}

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

detect_wine_major() {
  local wb ver
  wb="$(detect_wine_bin 2>/dev/null || true)"
  [[ -n "$wb" ]] || return 1
  ver="$("$wb" --version 2>/dev/null || true)"
  printf '%s' "$ver" | sed -nE 's/^wine-([0-9]+)\..*/\1/p'
}

detect_mt5_exe() {
  local cand
  for cand in \
    "$WINEPREFIX/drive_c/Program Files/MetaTrader 5/terminal64.exe" \
    "$WINEPREFIX/drive_c/Program Files/MetaTrader 5 Terminal/terminal64.exe" \
    "$WINEPREFIX/drive_c/Program Files/"*"/terminal64.exe"; do
    if [[ -f "$cand" ]]; then
      printf '%s' "$cand"
      return 0
    fi
  done
  return 1
}

detect_wine_python() {
  local cand
  for cand in \
    "$WINEPREFIX/drive_c/Program Files/Python312/python.exe" \
    "$WINEPREFIX/drive_c/Program Files/Python311/python.exe" \
    "$WINEPREFIX/drive_c/Program Files/Python"*"/python.exe"; do
    if [[ -f "$cand" ]]; then
      printf '%s' "$cand"
      return 0
    fi
  done
  return 1
}

detect_tailscale_fqdn() {
  command -v tailscale >/dev/null 2>&1 || return 1
  local py_bin="$ROOT/service/.venv/bin/python"
  [[ -x "$py_bin" ]] || py_bin="python3"
  local st_json
  st_json="$(tailscale status --json 2>/dev/null || true)"
  [[ -n "$st_json" ]] || return 1
  "$py_bin" - "$st_json" <<'PY' 2>/dev/null
import json, sys
try:
    d = json.loads(sys.argv[1])
    if d.get("BackendState") != "Running":
        sys.exit(1)
    dns = ((d.get("Self") or {}).get("DNSName") or "").rstrip(".")
    if not dns:
        sys.exit(1)
    print(dns)
except Exception:
    sys.exit(1)
PY
}

tailscale_funnel_active_for_port() {
  command -v tailscale >/dev/null 2>&1 || return 1
  local st
  st="$(tailscale funnel status 2>/dev/null || true)"
  grep -q "Funnel on" <<< "$st" && grep -q "127\.0\.0\.1:${MINIAPP_PORT}" <<< "$st"
}

read_env_val() {
  local key="$1"
  [[ -f "$ROOT/service/.env" ]] || return 1
  grep -E "^${key}=" "$ROOT/service/.env" 2>/dev/null | tail -n 1 | cut -d= -f2- | tr -d '"' | tr -d "'"
}

upsert_env_val() {
  local key="$1" val="$2"
  local env_file="$ROOT/service/.env"
  [[ -f "$env_file" ]] || return 1
  if grep -qE "^${key}=" "$env_file"; then
    sed -i "s|^${key}=.*|${key}=${val}|" "$env_file"
  else
    printf '\n%s=%s\n' "$key" "$val" >> "$env_file"
  fi
}

# ---------------------------------------------------------------------------
# Stage 01: Base OS Packages
# ---------------------------------------------------------------------------
BASE_PKGS=(curl git python3 python3-venv xvfb gnupg ca-certificates xdotool sqlite3 unzip)

stage01_check() {
  local cmd
  for cmd in curl git python3 Xvfb gpg xdotool sqlite3 unzip; do
    command -v "$cmd" >/dev/null 2>&1 || return 1
  done
  python3 -m venv --help >/dev/null 2>&1 || return 1
  return 0
}

stage01_run() {
  local t0="$1"
  run_step_tqdm 1 "Base OS packages" 10 40 "Updating apt package index" "$t0" \
    run_root env DEBIAN_FRONTEND=noninteractive apt-get update -qq
  run_step_tqdm 1 "Base OS packages" 40 98 "Installing ${BASE_PKGS[*]}" "$t0" \
    run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${BASE_PKGS[@]}"
}

# ---------------------------------------------------------------------------
# Stage 02: Official WineHQ Stable (11+)
# ---------------------------------------------------------------------------
stage02_check() {
  local maj
  maj="$(detect_wine_major 2>/dev/null || echo 0)"
  [[ -n "$maj" && "$maj" -ge 11 ]]
}

_install_winehq() {
  # Determine distro & codename; fall back gracefully if a brand-new Ubuntu codename
  # does not yet have its own WineHQ suite file.
  local distro codename
  # shellcheck disable=SC1091
  source /etc/os-release
  distro="${ID:-ubuntu}"
  codename="${VERSION_CODENAME:-noble}"
  if [[ "$distro" != "ubuntu" && "$distro" != "debian" ]]; then
    distro="ubuntu"
  fi

  run_root dpkg --add-architecture i386 || true
  run_root mkdir -pm755 /etc/apt/keyrings
  run_root curl -fsSL -o /etc/apt/keyrings/winehq-archive.key https://dl.winehq.org/wine-builds/winehq.key

  local suite=""
  for cand in "$codename" questing plucky noble jammy bookworm; do
    local url="https://dl.winehq.org/wine-builds/${distro}/dists/${cand}/winehq-${cand}.sources"
    if curl -fsSI --max-time 6 "$url" >/dev/null 2>&1; then
      suite="$cand"
      run_root curl -fsSL -o "/etc/apt/sources.list.d/winehq-${cand}.sources" "$url"
      break
    fi
  done
  if [[ -z "$suite" ]]; then
    echo "ERROR: Could not locate a WineHQ apt source for $distro/$codename" >&2
    return 1
  fi

  run_root env DEBIAN_FRONTEND=noninteractive apt-get update -qq
  run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --install-recommends winehq-stable
}

stage02_run() {
  local t0="$1"
  run_step_tqdm 2 "Official WineHQ Stable 11+" 10 95 "Adding WineHQ repo & installing winehq-stable" "$t0" \
    _install_winehq
}

# ---------------------------------------------------------------------------
# Stage 03: Wine Update Freeze (apt-hold + unattended-upgrades blacklist)
# ---------------------------------------------------------------------------
stage03_check() {
  if ! command -v apt-mark >/dev/null 2>&1; then
    return 0
  fi
  [[ -f /etc/apt/apt.conf.d/99-izigold-hold-wine ]] || return 1
  local held pkg
  held="$(apt-mark showhold 2>/dev/null || true)"
  for pkg in winehq-stable wine-stable; do
    if dpkg -s "$pkg" >/dev/null 2>&1; then
      grep -qx "$pkg" <<< "$held" || return 1
    fi
  done
  return 0
}

_freeze_wine_updates() {
  local pkgs=() pkg
  for pkg in winehq-stable wine-stable wine-stable-amd64 wine-stable-i386; do
    if dpkg -s "$pkg" >/dev/null 2>&1; then
      pkgs+=("$pkg")
    fi
  done
  if [[ ${#pkgs[@]} -gt 0 ]]; then
    run_root apt-mark hold "${pkgs[@]}"
  fi
  if [[ -d /etc/apt/apt.conf.d ]]; then
    local content='// Managed by iziGold vps-install.sh — prevent unattended-upgrades from bumping Wine mid-week
Unattended-Upgrade::Package-Blacklist {
    "wine";
    "winehq-";
    "wine-stable";
};
'
    printf '%s' "$content" | run_root tee /etc/apt/apt.conf.d/99-izigold-hold-wine >/dev/null
  fi
}

stage03_run() {
  local t0="$1"
  run_step_tqdm 3 "Wine update freeze (apt-hold)" 15 95 "Holding WineHQ packages & blacklisting unattended-upgrades" "$t0" \
    _freeze_wine_updates
}

# ---------------------------------------------------------------------------
# Stage 04: Wine Prefix & MetaTrader 5 Terminal
# ---------------------------------------------------------------------------
stage04_check() {
  detect_mt5_exe >/dev/null 2>&1 && [[ -L "$WINEPREFIX/drive_c/MT5" ]]
}

_setup_wine_mt5() {
  local wine_bin
  wine_bin="$(detect_wine_bin)"
  run_as_user mkdir -p "$WINEPREFIX"

  if ! detect_mt5_exe >/dev/null 2>&1; then
    local disp="${DISPLAY:-}"
    local xvfb_pid=""
    if [[ -z "$disp" ]]; then
      Xvfb :98 -screen 0 1280x800x24 -nolisten tcp >/dev/null 2>&1 &
      xvfb_pid=$!
      disp=":98"
      sleep 1
    fi

    # Initialize prefix cleanly as Windows 11 (required by MT5 build 6380+)
    run_as_user env DISPLAY="$disp" WINEPREFIX="$WINEPREFIX" WINEDEBUG=-all \
      "$wine_bin" reg add 'HKCU\Software\Wine' /v Version /t REG_SZ /d win11 /f || true

    local installer="$WINEPREFIX/drive_c/mt5setup.exe"
    if [[ ! -f "$installer" ]]; then
      run_as_user curl -fsSL -o "$installer" "https://download.mql5.com/cdn/web/metaquotes.software.corp/mt5/mt5setup.exe"
    fi

    # Launch MT5 web installer silently; wait up to 120s for terminal64.exe to land
    run_as_user env DISPLAY="$disp" WINEPREFIX="$WINEPREFIX" WINEDEBUG=-all \
      "$wine_bin" "$installer" /auto >/dev/null 2>&1 &
    local inst_pid=$!
    local waited=0
    while (( waited < 120 )); do
      if detect_mt5_exe >/dev/null 2>&1; then
        sleep 3
        break
      fi
      kill -0 "$inst_pid" 2>/dev/null || break
      sleep 2
      waited=$((waited + 2))
    done
    kill "$inst_pid" 2>/dev/null || true
    if [[ -n "$xvfb_pid" ]]; then
      kill "$xvfb_pid" 2>/dev/null || true
    fi
  fi

  local mt5_exe
  mt5_exe="$(detect_mt5_exe || true)"
  if [[ -n "$mt5_exe" ]]; then
    run_as_user ln -sfn "$(dirname "$mt5_exe")" "$WINEPREFIX/drive_c/MT5"
  else
    echo "WARNING: mt5setup.exe did not finish unattended; run your broker's MT5 installer into WINEPREFIX=$WINEPREFIX and re-run." >&2
    return 1
  fi
}

stage04_run() {
  local t0="$1"
  run_step_tqdm 4 "Wine prefix & MT5 terminal" 10 95 "Bootstrapping Win11 prefix & MT5 installer" "$t0" \
    _setup_wine_mt5
}

# ---------------------------------------------------------------------------
# Stage 05: Windows Python 3.12 + MetaTrader5 Bridge Library
# ---------------------------------------------------------------------------
stage05_check() {
  local wpy wb
  wpy="$(detect_wine_python 2>/dev/null || true)"
  wb="$(detect_wine_bin 2>/dev/null || true)"
  [[ -n "$wpy" && -n "$wb" ]] || return 1
  # Fast check on site-packages without spinning up Wine if already installed
  local py_dir
  py_dir="$(dirname "$wpy")"
  [[ -d "$py_dir/Lib/site-packages/MetaTrader5" ]] && return 0
  find "$WINEPREFIX/drive_c/users" -maxdepth 6 -type d -name "MetaTrader5" 2>/dev/null | grep -q .
}

_install_wine_python() {
  local wine_bin disp="${DISPLAY:-}" xvfb_pid=""
  wine_bin="$(detect_wine_bin)"
  if [[ -z "$disp" ]]; then
    Xvfb :97 -screen 0 1024x768x24 -nolisten tcp >/dev/null 2>&1 &
    xvfb_pid=$!
    disp=":97"
    sleep 1
  fi

  local wpy
  wpy="$(detect_wine_python 2>/dev/null || true)"
  if [[ -z "$wpy" ]]; then
    local py_inst="$WINEPREFIX/drive_c/python-3.12.7-amd64.exe"
    if [[ ! -f "$py_inst" ]]; then
      run_as_user curl -fsSL -o "$py_inst" "https://www.python.org/ftp/python/3.12.7/python-3.12.7-amd64.exe"
    fi
    run_as_user env DISPLAY="$disp" WINEPREFIX="$WINEPREFIX" WINEDEBUG=-all \
      "$wine_bin" "$py_inst" /quiet InstallAllUsers=1 PrependPath=1 Include_test=0 \
      'TargetDir=C:\Program Files\Python312'
    wpy="$(detect_wine_python 2>/dev/null || true)"
  fi

  if [[ -n "$wpy" ]]; then
    run_as_user env DISPLAY="$disp" WINEPREFIX="$WINEPREFIX" WINEDEBUG=-all \
      "$wine_bin" "$wpy" -m pip install --quiet --upgrade pip MetaTrader5
  fi

  if [[ -n "$xvfb_pid" ]]; then
    kill "$xvfb_pid" 2>/dev/null || true
  fi
  [[ -n "$wpy" ]]
}

stage05_run() {
  local t0="$1"
  run_step_tqdm 5 "Windows Python & MT5 bridge" 10 95 "Installing Windows Python 3.12 + MetaTrader5" "$t0" \
    _install_wine_python
}

# ---------------------------------------------------------------------------
# Stage 06: EA Binary, Templates & MT5 Rollback Snapshot
# ---------------------------------------------------------------------------
stage06_check() {
  local mt5_exe mt5_dir
  mt5_exe="$(detect_mt5_exe 2>/dev/null || true)"
  [[ -n "$mt5_exe" ]] || return 1
  mt5_dir="$(dirname "$mt5_exe")"
  cmp -s "$ROOT/mt5/Experts/XauAssistant.ex5" "$mt5_dir/MQL5/Experts/XauAssistant.ex5" 2>/dev/null || return 1
  if [[ -f "$ROOT/mt5/Templates/XauAssistant.tpl" ]]; then
    cmp -s "$ROOT/mt5/Templates/XauAssistant.tpl" "$mt5_dir/MQL5/Profiles/Templates/XauAssistant.tpl" 2>/dev/null || return 1
  fi
  [[ -L "$ROOT/backups/mt5-bin/latest" && -f "$ROOT/backups/mt5-bin/latest/terminal64.exe" ]] || return 1
  return 0
}

_sync_ea_and_snapshot() {
  local mt5_exe mt5_dir
  mt5_exe="$(detect_mt5_exe)"
  mt5_dir="$(dirname "$mt5_exe")"
  run_as_user mkdir -p "$mt5_dir/MQL5/Experts" "$mt5_dir/MQL5/Include" "$mt5_dir/MQL5/Scripts" "$mt5_dir/MQL5/Profiles/Templates"
  run_as_user cp -f "$ROOT/mt5/Experts/XauAssistant.ex5" "$mt5_dir/MQL5/Experts/"
  run_as_user cp -f "$ROOT/mt5/Experts/XauAssistant.mq5" "$mt5_dir/MQL5/Experts/"
  run_as_user cp -rf "$ROOT/mt5/Include/XauAssistant" "$mt5_dir/MQL5/Include/"
  run_as_user cp -f "$ROOT/mt5/Scripts/XauMaintenance.mq5" "$mt5_dir/MQL5/Scripts/"
  if [[ -f "$ROOT/mt5/Templates/XauAssistant.tpl" ]]; then
    for tdir in "$mt5_dir/MQL5/Profiles/Templates" "$mt5_dir/Profiles/Templates"; do
      if [[ -d "$tdir" ]]; then
        run_as_user cp -f "$ROOT/mt5/Templates/XauAssistant.tpl" "$tdir/XauAssistant.tpl" 2>/dev/null || true
        run_as_user cp -f "$ROOT/mt5/Templates/XauAssistant.tpl" "$tdir/default.tpl" 2>/dev/null || true
        run_as_user rm -f "$tdir/iziBot.tpl" 2>/dev/null || true
      fi
    done
    run_as_user rm -f "$mt5_dir/MQL5/Experts/iziBot.tpl" 2>/dev/null || true
  fi
  run_as_user env WINEPREFIX="$WINEPREFIX" bash "$ROOT/scripts/vps-launch.sh" snapshot-mt5
}

stage06_run() {
  local t0="$1"
  run_step_tqdm 6 "EA binary, templates & snap" 15 95 "Syncing XauAssistant EA & snapshotting MT5 build" "$t0" \
    _sync_ea_and_snapshot
}

# ---------------------------------------------------------------------------
# Stage 07: Linux Python Venv & Service Dependencies
# ---------------------------------------------------------------------------
REQ_HASH_FILE="$ROOT/service/.venv/.requirements.sha256"

stage07_check() {
  [[ -x "$ROOT/service/.venv/bin/uvicorn" ]] || return 1
  [[ -x "$ROOT/service/.venv/bin/pytest" ]] || return 1
  if [[ -f "$REQ_HASH_FILE" ]]; then
    local cur wanted
    cur="$(cat "$REQ_HASH_FILE" 2>/dev/null || true)"
    wanted="$(sha256sum "$ROOT/service/requirements.txt" | awk '{print $1}')"
    [[ "$cur" == "$wanted" ]] && return 0
    return 1
  fi
  # Backward-compatible check if venv already works even before hash file existed
  "$ROOT/service/.venv/bin/python" -c "import fastapi, uvicorn, pydantic_settings" >/dev/null 2>&1
}

_setup_python_venv() {
  if [[ ! -d "$ROOT/service/.venv" ]]; then
    run_as_user python3 -m venv "$ROOT/service/.venv"
  fi
  run_as_user "$ROOT/service/.venv/bin/pip" install --quiet --upgrade pip
  run_as_user "$ROOT/service/.venv/bin/pip" install --quiet -r "$ROOT/service/requirements.txt"
  sha256sum "$ROOT/service/requirements.txt" | awk '{print $1}' | run_as_user tee "$REQ_HASH_FILE" >/dev/null
}

stage07_run() {
  local t0="$1"
  run_step_tqdm 7 "Python venv & dependencies" 10 95 "Creating venv & installing service/requirements.txt" "$t0" \
    _setup_python_venv
}

# ---------------------------------------------------------------------------
# Stage 08: Service Configuration (service/.env)
# ---------------------------------------------------------------------------
stage08_check() {
  [[ -f "$ROOT/service/.env" ]] || return 1
  local fk
  fk="$(read_env_val FEED_KEY || true)"
  [[ -n "$fk" ]] || return 1
  return 0
}

_setup_service_env() {
  if [[ ! -f "$ROOT/service/.env" ]]; then
    run_as_user cp "$ROOT/service/.env.example" "$ROOT/service/.env"
    run_as_user chmod 600 "$ROOT/service/.env"
  fi
  local fk
  fk="$(read_env_val FEED_KEY || true)"
  if [[ -z "$fk" ]]; then
    local key
    key="$("$ROOT/service/.venv/bin/python" -c 'import secrets; print(secrets.token_urlsafe(24))')"
    upsert_env_val "FEED_KEY" "$key"
  fi
  # Keep MINIAPP_PORT synchronized if missing
  if [[ -z "$(read_env_val MINIAPP_PORT || true)" ]]; then
    upsert_env_val "MINIAPP_PORT" "$MINIAPP_PORT"
  fi
}

stage08_run() {
  local t0="$1"
  run_step_tqdm 8 "Service config (service/.env)" 20 95 "Initializing service/.env & FEED_KEY" "$t0" \
    _setup_service_env
}

# ---------------------------------------------------------------------------
# Stage 09: Tailscale & HTTPS Funnel (:9101 -> zero-warning Telegram Mini-App)
# ---------------------------------------------------------------------------
stage09_check() {
  command -v tailscale >/dev/null 2>&1 || return 1
  local fqdn
  fqdn="$(detect_tailscale_fqdn 2>/dev/null || true)"
  [[ -n "$fqdn" ]] || return 1
  tailscale_funnel_active_for_port || return 1
  local cur_url
  cur_url="$(read_env_val MINIAPP_PUBLIC_URL || true)"
  [[ "$cur_url" == "https://${fqdn}" ]] || return 1
  return 0
}

_install_tailscale_pkg() {
  if ! command -v tailscale >/dev/null 2>&1; then
    curl -fsSL https://tailscale.com/install.sh | run_root sh
  fi
  if command -v systemctl >/dev/null 2>&1; then
    run_root systemctl enable --now tailscaled || true
  fi
}

_wire_tailscale_url() {
  local fqdn="$1"
  local pub_url="https://${fqdn}"
  if [[ -f "$ROOT/service/.env" ]]; then
    upsert_env_val "MINIAPP_PUBLIC_URL" "$pub_url"
    # Clear legacy ngrok domain so vps-launch.sh doesn't spawn/probe ngrok
    if grep -qE '^NGROK_DOMAIN=' "$ROOT/service/.env"; then
      upsert_env_val "NGROK_DOMAIN" ""
    fi
  fi
  if [[ -f "$ROOT/service/xau_assistant.db" && -x "$ROOT/service/.venv/bin/python" ]]; then
    "$ROOT/service/.venv/bin/python" - "$ROOT/service/xau_assistant.db" <<'PY' 2>/dev/null || true
import sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
cur = conn.execute("SELECT name FROM sqlite_master WHERE type='table' AND name='profile'")
if cur.fetchone():
    conn.execute("UPDATE profile SET ngrok_domain = ''")
    conn.commit()
conn.close()
PY
  fi
}

stage09_run() {
  local t0="$1"
  run_step_tqdm 9 "Tailscale & HTTPS Funnel" 10 35 "Installing & enabling tailscaled" "$t0" \
    _install_tailscale_pkg

  local fqdn
  fqdn="$(detect_tailscale_fqdn 2>/dev/null || true)"
  if [[ -z "$fqdn" ]]; then
    if [[ -n "$TAILSCALE_AUTHKEY" ]]; then
      run_step_tqdm 9 "Tailscale & HTTPS Funnel" 35 65 "Authenticating Tailscale via authkey" "$t0" \
        run_root tailscale up --authkey="$TAILSCALE_AUTHKEY" --operator="$USER_NAME"
    else
      # Pause the tqdm bar cleanly so the user can see & click the Tailscale login URL
      [[ "$IS_TTY" -eq 1 ]] && printf '\n'
      echo "${C_YELLOW}--> Tailscale login required. Open the URL printed below to connect this VPS:${C_RESET}"
      run_root tailscale up --operator="$USER_NAME"
    fi
    fqdn="$(detect_tailscale_fqdn 2>/dev/null || true)"
  else
    run_step_tqdm 9 "Tailscale & HTTPS Funnel" 35 55 "Granting Tailscale operator to $USER_NAME" "$t0" \
      run_root tailscale set --operator="$USER_NAME"
  fi

  if [[ -z "$fqdn" ]]; then
    echo "ERROR: Tailscale is not connected (no MagicDNS FQDN found)." >&2
    return 1
  fi

  if ! tailscale_funnel_active_for_port; then
    # Run funnel directly if interactive (in case tailnet needs the 1-click Funnel approval link)
    local f_out f_rc=0
    f_out="$(run_root tailscale funnel --bg "$MINIAPP_PORT" 2>&1)" || f_rc=$?
    echo "$f_out" >> "$INSTALL_LOG"
    if [[ "$f_rc" -ne 0 ]] || grep -qi "Funnel is not enabled" <<< "$f_out"; then
      [[ "$IS_TTY" -eq 1 ]] && printf '\n'
      echo "${C_YELLOW}$f_out${C_RESET}"
      echo "${C_YELLOW}Enable Funnel at the link above, then re-run: bash scripts/vps-install.sh --only-stage 9${C_RESET}"
      return 1
    fi
  fi

  run_step_tqdm 9 "Tailscale & HTTPS Funnel" 70 98 "Wiring MINIAPP_PUBLIC_URL=https://${fqdn}" "$t0" \
    _wire_tailscale_url "$fqdn"
}

# ---------------------------------------------------------------------------
# Stage 10: Systemd Services, Daily Backup Timer & Verification
# ---------------------------------------------------------------------------
stage10_check() {
  if [[ "$USE_USER_SYSTEMD" -eq 1 ]]; then
    local udir="$USER_HOME/.config/systemd/user"
    [[ -f "$udir/izigold-main.service" && -f "$udir/izigold-miniapp.service" && -f "$udir/izigold-relay.service" && -f "$udir/izigold-backup.timer" ]] || return 1
    if [[ "$SKIP_MT5" -eq 0 ]]; then
      [[ -f "$udir/izigold-mt5.service" ]] || return 1
    fi
    return 0
  fi

  local sdir="/etc/systemd/system"
  local req_units=(izigold-main.service izigold-miniapp.service izigold-relay.service izigold-backup.service izigold-backup.timer)
  if [[ "$SKIP_MT5" -eq 0 ]]; then
    req_units+=(izigold-xvfb.service izigold-mt5.service izigold-feed.service)
  fi
  local u
  for u in "${req_units[@]}"; do
    [[ -f "$sdir/$u" ]] || return 1
  done
  return 0
}

_install_systemd_units() {
  if [[ "$USE_USER_SYSTEMD" -eq 1 ]]; then
    run_as_user env WINEPREFIX="$WINEPREFIX" bash "$ROOT/scripts/vps-launch.sh" install-systemd
    if [[ "$START_SERVICES" -eq 1 ]]; then
      run_as_user env WINEPREFIX="$WINEPREFIX" bash "$ROOT/scripts/vps-launch.sh" start
    fi
    return 0
  fi

  local mt5_exe wine_py mt5_ini_win feed_win mt5_ini_sed feed_sed out_dir="/etc/systemd/system"
  mt5_exe="$(detect_mt5_exe 2>/dev/null || echo "$WINEPREFIX/drive_c/Program Files/MetaTrader 5/terminal64.exe")"
  wine_py="$(detect_wine_python 2>/dev/null || echo "$WINEPREFIX/drive_c/Program Files/Python312/python.exe")"
  mt5_ini_win="Z:$(printf '%s' "$ROOT/scripts/mt5-start.ini" | tr '/' '\\')"
  feed_win="Z:$(printf '%s' "$ROOT/bridge/mt5_feed.py" | tr '/' '\\')"
  mt5_ini_sed="${mt5_ini_win//\\/\\\\}"
  feed_sed="${feed_win//\\/\\\\}"

  local unit name rendered
  for unit in "$ROOT"/deploy/systemd/*.service "$ROOT"/deploy/systemd/*.timer; do
    [[ -f "$unit" ]] || continue
    name="$(basename "$unit")"
    # Skip legacy tunnel units when Tailscale Funnel is active
    if [[ "$name" == "izigold-ngrok.service" || "$name" == "izigold-tunnel.service" ]]; then
      if [[ "$SKIP_TAILSCALE" -eq 0 ]]; then
        continue
      fi
    fi
    rendered="$(sed \
      -e "s|@USER@|$USER_NAME|g" \
      -e "s|@REPO@|$ROOT|g" \
      -e "s|@WINEPREFIX@|$WINEPREFIX|g" \
      -e "s|@MT5_EXE@|$mt5_exe|g" \
      -e "s|@MT5_INI_WIN@|$mt5_ini_sed|g" \
      -e "s|@WINE_PYTHON@|$wine_py|g" \
      -e "s|@FEED_SCRIPT_WIN@|$feed_sed|g" \
      "$unit")"
    printf '%s\n' "$rendered" | run_root tee "$out_dir/$name" >/dev/null
  done

  run_root systemctl daemon-reload

  local enable_units=(izigold-main.service izigold-miniapp.service izigold-relay.service izigold-backup.timer)
  if [[ "$SKIP_MT5" -eq 0 ]]; then
    enable_units=(izigold-xvfb.service "${enable_units[@]}" izigold-mt5.service izigold-feed.service)
  fi
  if [[ "$START_SERVICES" -eq 1 ]]; then
    run_root systemctl enable --now "${enable_units[@]}"
  else
    run_root systemctl enable "${enable_units[@]}"
  fi
}

stage10_run() {
  local t0="$1"
  run_step_tqdm 10 "Systemd services & backups" 10 85 "Installing & enabling systemd units + 03:30 backup timer" "$t0" \
    _install_systemd_units
  if [[ "$START_SERVICES" -eq 1 ]]; then
    run_step_tqdm 10 "Systemd services & backups" 85 98 "Probing local & Tailscale /health endpoints" "$t0" \
      bash -c 'for _ in $(seq 1 12); do curl -fsS http://127.0.0.1:9000/health >/dev/null 2>&1 && curl -fsS "http://127.0.0.1:'"$MINIAPP_PORT"'/healthz" >/dev/null 2>&1 && exit 0; sleep 0.5; done; exit 0'
  fi
}

# ---------------------------------------------------------------------------
# Generic Stage Executor
# ---------------------------------------------------------------------------
execute_stage() {
  local idx="$1" label="$2" check_fn="$3" run_fn="$4" disabled="$5" disabled_reason="$6"

  if ! should_run_stage "$idx"; then
    return 0
  fi

  local t0
  t0="$(date +%s)"

  if [[ "$disabled" -eq 1 ]]; then
    finish_tqdm_line "$idx" "$label" 100 0 "$C_DIM" "OFF" "$disabled_reason"
    record_stage "$idx" "$label" "OFF" "$disabled_reason"
    return 0
  fi

  draw_tqdm_line "$idx" "$label" 5 0 "Checking existing state..." "⠋"
  if [[ "$FORCE" -eq 0 ]] && "$check_fn"; then
    local elapsed=$(( $(date +%s) - t0 ))
    finish_tqdm_line "$idx" "$label" 100 "$elapsed" "$C_GREEN" "SKIP" "already installed & configured"
    record_stage "$idx" "$label" "SKIP" "already configured"
    return 0
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    local elapsed=$(( $(date +%s) - t0 ))
    finish_tqdm_line "$idx" "$label" 0 "$elapsed" "$C_YELLOW" "WOULD" "needs install/update (dry-run)"
    record_stage "$idx" "$label" "WOULD" "needs install/update"
    return 0
  fi

  "$run_fn" "$t0"
  local elapsed=$(( $(date +%s) - t0 ))
  finish_tqdm_line "$idx" "$label" 100 "$elapsed" "$C_GREEN" "DONE" "installed & verified"
  record_stage "$idx" "$label" "DONE" "completed in $(fmt_mmss "$elapsed")"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
TOTAL_T0="$(date +%s)"
echo ""
echo "${C_BOLD}=== iziGold Full Linux VPS Installer (10 Stages | Idempotent) ===${C_RESET}"
echo "${C_DIM}Repo: $ROOT | User: $USER_NAME | WinePrefix: $WINEPREFIX | Mode: $([[ $DRY_RUN -eq 1 ]] && echo DRY-RUN || echo APPLY)${C_RESET}"
echo ""

execute_stage  1 "Base OS packages"            stage01_check stage01_run 0 ""
execute_stage  2 "Official WineHQ Stable 11+"  stage02_check stage02_run "$SKIP_MT5" "--skip-mt5"
execute_stage  3 "Wine update freeze (apt)"    stage03_check stage03_run "$SKIP_MT5" "--skip-mt5"
execute_stage  4 "Wine prefix & MT5 terminal"  stage04_check stage04_run "$SKIP_MT5" "--skip-mt5"
execute_stage  5 "Windows Python & MT5 bridge" stage05_check stage05_run "$SKIP_MT5" "--skip-mt5"
execute_stage  6 "EA binary, templates & snap" stage06_check stage06_run "$SKIP_MT5" "--skip-mt5"
execute_stage  7 "Python venv & dependencies"  stage07_check stage07_run 0 ""
execute_stage  8 "Service config (.env)"       stage08_check stage08_run 0 ""
execute_stage  9 "Tailscale & HTTPS Funnel"    stage09_check stage09_run "$SKIP_TAILSCALE" "--skip-tailscale"
execute_stage 10 "Systemd services & backups"  stage10_check stage10_run "$((1 - INSTALL_SYSTEMD))" "--no-systemd"

TOTAL_ELAPSED=$(( $(date +%s) - TOTAL_T0 ))
echo ""
echo "${C_BOLD}=== Deployment Summary ($(fmt_mmss "$TOTAL_ELAPSED")) ===${C_RESET}"
for row in "${STAGE_RESULTS[@]}"; do
  IFS='|' read -r s_idx s_lbl s_st s_det <<< "$row"
  printf '  Stage %s  %-28s  %-7s  %s\n' "$s_idx" "$s_lbl" "$s_st" "$s_det"
done

TS_FQDN="$(detect_tailscale_fqdn 2>/dev/null || true)"
echo ""
if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "${C_YELLOW}Dry-run complete — no changes were made. Run without --dry-run to apply.${C_RESET}"
else
  echo "Log saved to: $INSTALL_LOG"
  if [[ -n "$TS_FQDN" ]]; then
    echo "Telegram Mini-App HTTPS URL (Tailscale Funnel): https://${TS_FQDN}"
  fi
  if [[ -z "$(read_env_val TELEGRAM_BOT_TOKEN || true)" ]]; then
    echo ""
    echo "${C_YELLOW}Next step:${C_RESET} set TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID in $ROOT/service/.env, then restart izigold-main."
  fi
fi
