#!/usr/bin/env bash
set -euo pipefail

# Native Linux launcher for iziWave (vps branch).
# Usage:
#   vps-launch.sh [start|stop|restart|status|logs [name]] [--skip-mt5] [--restart-mt5]

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN_DIR="$ROOT/.run"
mkdir -p "$RUN_DIR"

CMD="start"
SKIP_MT5=0
RESTART_MT5=0
LOG_TARGET=""
MT5_SNAPSHOT_ONLY_HEALTHY=0
MT5_ROLLBACK_TARGET=""
MT5_SKIP_UPDATE_OVERRIDE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    start|stop|restart|status|logs|update|install-systemd|snapshot-mt5|rollback-mt5|watchdog|install-watchdog|_run-mt5|_run-feed)
      CMD="$1"
      shift
      if [[ "$CMD" == "logs" && $# -gt 0 && "${1:0:1}" != "-" ]]; then
        LOG_TARGET="$1"
        shift
      elif [[ "$CMD" == "rollback-mt5" && $# -gt 0 && "${1:0:1}" != "-" ]]; then
        MT5_ROLLBACK_TARGET="$1"
        shift
      fi
      ;;
    --skip-mt5)
      SKIP_MT5=1
      shift
      ;;
    --restart-mt5)
      RESTART_MT5=1
      shift
      ;;
    --allow-mt5-update)
      MT5_SKIP_UPDATE_OVERRIDE="0"
      shift
      ;;
    --only-if-healthy)
      MT5_SNAPSHOT_ONLY_HEALTHY=1
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: izivps [start|stop|restart|status|logs [service]|snapshot-mt5|rollback-mt5 [tag]] [flags]

Commands:
  start                Start all vps-branch services (default; skips already running ones)
  stop                 Stop all vps-branch services (gracefully closes MT5 via stop-mt5.sh)
  restart              Stop then start all services
  status               Show process status, Wine/MT5 pinning info, and live health checks
  logs [name]          Tail logs (main|miniapp|relay|ngrok|mt5|feed, or all if omitted)
  update               Backup DB, git pull --ff-only, and selectively restart changed services
  install-systemd      Install & enable rootless systemd --user units + daily backup timer (replaces cron)
  snapshot-mt5         Save known-good terminal64.exe + metaeditor64.exe to backups/mt5-bin/
  rollback-mt5 [tag]   Restore a previous known-good MT5 binary snapshot (or list if none given/needed)
  watchdog             Legacy nohup health check (unneeded once systemd --user is installed)
  install-watchdog     Legacy cron watchdog installer (use install-systemd instead)

Flags:
  --skip-mt5           Do not start Wine MT5 terminal or MT5 feed bridge
  --restart-mt5        Gracefully restart MT5 and feed bridge before starting
  --allow-mt5-update   Omit /skipupdate on MT5 launch (for planned weekend MT5 build upgrades)
  --only-if-healthy    With snapshot-mt5: only snapshot when MT5 is running with a fresh heartbeat
EOF
      exit 0
      ;;
    *)
      echo "Unknown argument: $1 (try --help)" >&2
      exit 2
      ;;
  esac
done

# Load service/.env safely when present
if [[ -f "$ROOT/service/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$ROOT/service/.env"
  set +a
fi

MINIAPP_PORT="${MINIAPP_PORT:-9101}"
WINEPREFIX="${WINEPREFIX:-$HOME/.mt5}"
MT5_SKIP_UPDATE="${MT5_SKIP_UPDATE:-1}"
if [[ -n "$MT5_SKIP_UPDATE_OVERRIDE" ]]; then
  MT5_SKIP_UPDATE="$MT5_SKIP_UPDATE_OVERRIDE"
fi
MT5_BIN_BACKUP_DIR="$ROOT/backups/mt5-bin"
DISP="${DISPLAY:-:0}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
if [[ -z "${XAUTHORITY:-}" ]]; then
  _xauth_cand="$(ls -t "$XDG_RUNTIME_DIR"/.mutter-Xwaylandauth.* "$XDG_RUNTIME_DIR"/gdm/Xauthority "$HOME/.Xauthority" 2>/dev/null | head -n 1 || true)"
  if [[ -n "$_xauth_cand" ]]; then
    export XAUTHORITY="$_xauth_cand"
  fi
fi

# shellcheck source=scripts/lib/wine_env.sh
source "$ROOT/scripts/lib/wine_env.sh"

detect_mt5_build_tag() {
  local mt5_exe="$1"
  local mt5_dir sha build="unknown" latest_log
  mt5_dir="$(dirname "$mt5_exe")"
  sha="$(sha256sum "$mt5_exe" 2>/dev/null | awk '{print substr($1,1,8)}')"
  latest_log="$(ls -t "$mt5_dir/logs/"*.log 2>/dev/null | head -n 1 || true)"
  if [[ -n "$latest_log" && -f "$latest_log" ]]; then
    local py_bin="$ROOT/service/.venv/bin/python"
    [[ -x "$py_bin" ]] || py_bin="python3"
    build="$("$py_bin" - "$latest_log" <<'PY' 2>/dev/null || echo unknown
import re, sys
try:
    raw = open(sys.argv[1], "rb").read()
    txt = raw.decode("utf-16-le", errors="ignore") if b"\x00" in raw[:256] else raw.decode("utf-8", errors="ignore")
    m = re.findall(r"MetaTrader\s+5[^\r\n]*?build\s+(\d{4,5})", txt)
    print(m[-1] if m else "unknown")
except Exception:
    print("unknown")
PY
)"
  fi
  printf 'build-%s-%s' "${build:-unknown}" "${sha:-nosha}"
}

mt5_heartbeat_is_fresh() {
  local py_bin="$ROOT/service/.venv/bin/python"
  [[ -x "$py_bin" ]] || py_bin="python3"
  local state_json
  state_json="$(curl -fsS --max-time 2 http://127.0.0.1:9000/api/state 2>/dev/null || true)"
  [[ -n "$state_json" ]] || return 1
  "$py_bin" - "$state_json" <<'PY'
import json, sys, time
try:
    data = json.loads(sys.argv[1])
except Exception:
    sys.exit(1)
now = time.time()
ages = []
for key in ("age_s", "heartbeat_age_s"):
    val = data.get(key)
    if isinstance(val, (int, float)):
        ages.append(float(val))
for group in ("heartbeats", "symbols"):
    for sym_data in (data.get(group) or {}).values():
        if isinstance(sym_data, dict):
            for key in ("age_s", "heartbeat_age_s"):
                a = sym_data.get(key)
                if isinstance(a, (int, float)):
                    ages.append(float(a))
            ts = sym_data.get("heartbeat_ts") or sym_data.get("ts")
            if isinstance(ts, (int, float)) and ts > 0:
                ages.append(max(0.0, now - float(ts)))
sys.exit(0 if (ages and min(ages) <= 60.0) else 1)
PY
}

detect_ngrok() {
  if [[ -x "$RUN_DIR/ngrok" ]]; then
    printf '%s' "$RUN_DIR/ngrok"
    return 0
  fi
  command -v ngrok 2>/dev/null || return 1
}

pid_alive() {
  local name="$1"
  local pidfile="$RUN_DIR/vps-${name}.pid"
  if [[ -f "$pidfile" ]]; then
    local pid
    pid="$(tr -d '[:space:]' < "$pidfile")"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      printf '%s' "$pid"
      return 0
    fi
  fi
  return 1
}

is_running() {
  local name="$1"
  if pid_alive "$name" >/dev/null 2>&1; then
    return 0
  fi
  case "$name" in
    mt5)     pgrep -f "terminal64\.exe" >/dev/null 2>&1 ;;
    feed)    pgrep -f "mt5_feed\.py" >/dev/null 2>&1 ;;
    relay)   pgrep -f "mt5_relay\.py" >/dev/null 2>&1 ;;
    main)    pgrep -f "uvicorn app\.main:app" >/dev/null 2>&1 ;;
    miniapp) pgrep -f "uvicorn app\.miniapp:app" >/dev/null 2>&1 ;;
    ngrok)   pgrep -f "ngrok http" >/dev/null 2>&1 ;;
    *)       return 1 ;;
  esac
}

get_pid_label() {
  local name="$1"
  local pid=""
  if pid="$(pid_alive "$name" 2>/dev/null)"; then
    printf '%s' "$pid"
    return 0
  fi
  case "$name" in
    mt5)     pgrep -f "terminal64\.exe" | head -1 ;;
    feed)    pgrep -f "mt5_feed\.py" | head -1 ;;
    relay)   pgrep -f "mt5_relay\.py" | head -1 ;;
    main)    pgrep -f "uvicorn app\.main:app" | head -1 ;;
    miniapp) pgrep -f "uvicorn app\.miniapp:app" | head -1 ;;
    ngrok)   pgrep -f "ngrok http" | head -1 ;;
  esac
}

stop_by_pidfile() {
  local name="$1"
  local pidfile="$RUN_DIR/vps-${name}.pid"
  local pid=""
  if pid="$(pid_alive "$name" 2>/dev/null)"; then
    echo "Stopping $name (PID $pid)..."
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 1 15); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.2
    done
    kill -9 "$pid" 2>/dev/null || true
  fi
  rm -f "$pidfile"
}

sync_ea_binary() {
  local mt5_exe="$1"
  local mt5_dir
  mt5_dir="$(dirname "$mt5_exe")"
  if [[ -f "$ROOT/mt5/Experts/iziWave.ex5" && -d "$mt5_dir/MQL5/Experts" ]]; then
    if ! cmp -s "$ROOT/mt5/Experts/iziWave.ex5" "$mt5_dir/MQL5/Experts/iziWave.ex5" 2>/dev/null; then
      cp -f "$ROOT/mt5/Experts/iziWave.ex5" "$mt5_dir/MQL5/Experts/"
      cp -f "$ROOT/mt5/Experts/iziWave.mq5" "$mt5_dir/MQL5/Experts/"
      cp -rf "$ROOT/mt5/Include/iziWave" "$mt5_dir/MQL5/Include/"
      echo "Synced updated iziWave.ex5 into Wine MT5."
    fi
  fi
  if [[ -f "$ROOT/mt5/Templates/iziWave.tpl" ]]; then
    for tdir in "$mt5_dir/MQL5/Profiles/Templates" "$mt5_dir/Profiles/Templates"; do
      if [[ -d "$tdir" ]]; then
        cp -f "$ROOT/mt5/Templates/iziWave.tpl" "$tdir/iziWave.tpl" 2>/dev/null || true
        cp -f "$ROOT/mt5/Templates/iziWave.tpl" "$tdir/default.tpl" 2>/dev/null || true
        rm -f "$tdir/iziBot.tpl" "$tdir/XauAssistant.tpl" 2>/dev/null || true
      fi
    done
    rm -f "$mt5_dir/MQL5/Experts/iziBot.tpl" 2>/dev/null || true
  fi
}

SYSTEMD_USER_DIR="$HOME/.config/systemd/user"

use_systemd() {
  [[ -f "$SYSTEMD_USER_DIR/iziwave-main.service" ]] && command -v systemctl >/dev/null 2>&1 && systemctl --user status >/dev/null 2>&1
}

cmd_status() {
  local branch mgr="nohup"
  branch="$(git -C "$ROOT" branch --show-current 2>/dev/null || echo unknown)"
  local use_sys_systemd=0
  if [[ -f /etc/systemd/system/iziwave-main.service ]] && command -v systemctl >/dev/null 2>&1; then
    use_sys_systemd=1
  fi

  if [[ "$use_sys_systemd" -eq 1 ]]; then
    if [[ "$need_py" -eq 1 ]]; then
      echo "    Restarting iziwave-main & iziwave-miniapp..."
      sudo systemctl restart iziwave-main.service iziwave-miniapp.service
    fi
    if [[ "$need_relay" -eq 1 ]]; then
      echo "    Restarting iziwave-relay..."
      sudo systemctl restart iziwave-relay.service
    fi
    if [[ "$need_mt5" -eq 1 ]]; then
      echo "    Syncing updated EA & gracefully restarting iziwave-mt5..."
      sudo systemctl restart iziwave-mt5.service
    fi
    if [[ "$need_feed" -eq 1 ]]; then
      echo "    Restarting iziwave-feed..."
      sudo systemctl restart iziwave-feed.service
    fi
    if [[ "$need_py$need_relay$need_feed$need_mt5" == "0000" ]]; then
      echo "    Static/docs/test changes only -> 0 restarts needed (live immediately)."
    fi
  elif use_systemd; then mgr="systemd --user"; fi
  echo "=== iziWave VPS Status (branch: $branch | manager: $mgr) ==="
  local name pid unit_st
  for name in main miniapp relay ngrok mt5 feed; do
    if [[ "$name" == "ngrok" && -z "${NGROK_DOMAIN:-}" && ! -f "$SYSTEMD_USER_DIR/iziwave-ngrok.service" ]] && ! is_running ngrok; then
      continue
    fi
    if use_systemd && [[ -f "$SYSTEMD_USER_DIR/iziwave-${name}.service" ]]; then
      unit_st="$(systemctl --user is-active "iziwave-${name}.service" 2>/dev/null || true)"
      pid="$(systemctl --user show -p MainPID --value "iziwave-${name}.service" 2>/dev/null || true)"
      if [[ "$unit_st" == "active" ]]; then
        [[ -z "$pid" || "$pid" == "0" ]] && pid="$(get_pid_label "$name" || true)"
        printf "  %-8s UP   (PID %s | systemd)\n" "$name" "${pid:-?}"
      else
        printf "  %-8s DOWN (%s)\n" "$name" "${unit_st:-inactive}"
      fi
    elif is_running "$name"; then
      pid="$(get_pid_label "$name" || true)"
      printf "  %-8s UP   (PID %s)\n" "$name" "${pid:-?}"
    else
      printf "  %-8s DOWN\n" "$name"
    fi
  done

  echo ""
  echo "Health checks:"
  local main_h mini_h ngrok_h
  main_h="$(curl -fsS --max-time 2 http://127.0.0.1:9000/health 2>/dev/null || echo 'UNREACHABLE')"
  mini_h="$(curl -fsS --max-time 2 "http://127.0.0.1:${MINIAPP_PORT}/healthz" 2>/dev/null || echo 'UNREACHABLE')"
  echo "  main    (127.0.0.1:9000):           $main_h"
  echo "  miniapp (127.0.0.1:${MINIAPP_PORT}):           $mini_h"
  if [[ -n "${NGROK_DOMAIN:-}" ]]; then
    ngrok_h="$(curl -fsS --max-time 4 -H 'ngrok-skip-browser-warning: true' "https://${NGROK_DOMAIN}/healthz" 2>/dev/null || echo 'UNREACHABLE')"
    echo "  ngrok   (https://${NGROK_DOMAIN}): $ngrok_h"
  elif [[ -n "${MINIAPP_PUBLIC_URL:-}" ]]; then
    local pub_url="${MINIAPP_PUBLIC_URL%/}"
    local pub_h
    pub_h="$(curl -fsS --max-time 4 "${pub_url}/healthz" 2>/dev/null || echo 'UNREACHABLE')"
    echo "  public  (${pub_url}): $pub_h"
  fi

  local wb wver hold_lbl snap_lbl skip_lbl
  wb="$(detect_wine_bin 2>/dev/null || true)"
  if [[ -n "$wb" ]]; then
    wver="$("$wb" --version 2>/dev/null || echo unknown)"
  else
    wver="not found"
  fi
  if command -v apt-mark >/dev/null 2>&1; then
    if apt-mark showhold 2>/dev/null | grep -q '^winehq-stable$'; then
      hold_lbl="HELD"
    else
      hold_lbl="UNHELD (pin: sudo apt-mark hold winehq-stable wine-stable wine-stable-amd64)"
    fi
  else
    hold_lbl="n/a"
  fi
  skip_lbl="$( [[ "${MT5_SKIP_UPDATE:-1}" != "0" ]] && echo "ON (/skipupdate)" || echo "OFF" )"
  snap_lbl="none"
  if [[ -L "$MT5_BIN_BACKUP_DIR/latest" ]]; then
    snap_lbl="$(basename "$(readlink -f "$MT5_BIN_BACKUP_DIR/latest" 2>/dev/null || echo none)")"
  fi
  echo ""
  echo "Wine / MT5 Guardrails:"
  echo "  wine:     ${wver} (${wb:-none}) | apt-hold: ${hold_lbl}"
  echo "  mt5:      skipupdate=${skip_lbl} | latest snapshot: ${snap_lbl}"
}

cmd_stop() {
  echo "==> Stopping iziWave VPS stack..."
  local use_sys_systemd=0
  if [[ -f /etc/systemd/system/iziwave-main.service ]] && command -v systemctl >/dev/null 2>&1; then
    use_sys_systemd=1
  fi

  if [[ "$use_sys_systemd" -eq 1 ]]; then
    if [[ "$need_py" -eq 1 ]]; then
      echo "    Restarting iziwave-main & iziwave-miniapp..."
      sudo systemctl restart iziwave-main.service iziwave-miniapp.service
    fi
    if [[ "$need_relay" -eq 1 ]]; then
      echo "    Restarting iziwave-relay..."
      sudo systemctl restart iziwave-relay.service
    fi
    if [[ "$need_mt5" -eq 1 ]]; then
      echo "    Syncing updated EA & gracefully restarting iziwave-mt5..."
      sudo systemctl restart iziwave-mt5.service
    fi
    if [[ "$need_feed" -eq 1 ]]; then
      echo "    Restarting iziwave-feed..."
      sudo systemctl restart iziwave-feed.service
    fi
    if [[ "$need_py$need_relay$need_feed$need_mt5" == "0000" ]]; then
      echo "    Static/docs/test changes only -> 0 restarts needed (live immediately)."
    fi
  elif use_systemd; then
    for name in feed mt5 ngrok relay miniapp main; do
      if [[ -f "$SYSTEMD_USER_DIR/iziwave-${name}.service" ]]; then
        systemctl --user stop "iziwave-${name}.service" 2>/dev/null || true
      fi
    done
    echo "All systemd --user services stopped."
    return 0
  fi
  stop_by_pidfile feed
  pkill -f "mt5_feed\.py" 2>/dev/null || true

  if is_running mt5; then
    WINEPREFIX="$WINEPREFIX" bash "$ROOT/scripts/stop-mt5.sh" || true
  fi
  rm -f "$RUN_DIR/vps-mt5.pid"

  stop_by_pidfile ngrok
  pkill -f "ngrok http" 2>/dev/null || true

  stop_by_pidfile relay
  pkill -f "mt5_relay\.py" 2>/dev/null || true

  stop_by_pidfile miniapp
  pkill -f "uvicorn app\.miniapp:app" 2>/dev/null || true

  stop_by_pidfile main
  pkill -f "uvicorn app\.main:app" 2>/dev/null || true

  echo "All services stopped."
}

cmd_start() {
  local use_sys_systemd=0
  if [[ -f /etc/systemd/system/iziwave-main.service ]] && command -v systemctl >/dev/null 2>&1; then
    use_sys_systemd=1
  fi

  if [[ "$use_sys_systemd" -eq 1 ]]; then
    if [[ "$need_py" -eq 1 ]]; then
      echo "    Restarting iziwave-main & iziwave-miniapp..."
      sudo systemctl restart iziwave-main.service iziwave-miniapp.service
    fi
    if [[ "$need_relay" -eq 1 ]]; then
      echo "    Restarting iziwave-relay..."
      sudo systemctl restart iziwave-relay.service
    fi
    if [[ "$need_mt5" -eq 1 ]]; then
      echo "    Syncing updated EA & gracefully restarting iziwave-mt5..."
      sudo systemctl restart iziwave-mt5.service
    fi
    if [[ "$need_feed" -eq 1 ]]; then
      echo "    Restarting iziwave-feed..."
      sudo systemctl restart iziwave-feed.service
    fi
    if [[ "$need_py$need_relay$need_feed$need_mt5" == "0000" ]]; then
      echo "    Static/docs/test changes only -> 0 restarts needed (live immediately)."
    fi
  elif use_systemd; then
    local units=(iziwave-main.service iziwave-miniapp.service iziwave-relay.service)
    [[ -f "$SYSTEMD_USER_DIR/iziwave-ngrok.service" ]] && units+=(iziwave-ngrok.service)
    if [[ "$SKIP_MT5" -eq 0 ]]; then
      [[ -f "$SYSTEMD_USER_DIR/iziwave-mt5.service" ]] && units+=(iziwave-mt5.service)
      [[ -f "$SYSTEMD_USER_DIR/iziwave-feed.service" ]] && units+=(iziwave-feed.service)
    fi
    if [[ "$RESTART_MT5" -eq 1 && "$SKIP_MT5" -eq 0 ]]; then
      systemctl --user restart iziwave-mt5.service iziwave-feed.service 2>/dev/null || true
    fi
    systemctl --user start "${units[@]}"
    for _ in $(seq 1 15); do
      if curl -fsS http://127.0.0.1:9000/health >/dev/null 2>&1 && \
         curl -fsS "http://127.0.0.1:${MINIAPP_PORT}/healthz" >/dev/null 2>&1; then
        break
      fi
      sleep 0.5
    done
    echo ""
    cmd_status
    return 0
  fi

  local branch
  branch="$(git -C "$ROOT" branch --show-current 2>/dev/null || echo unknown)"
  if [[ "$branch" != "vps" ]]; then
    echo "WARNING: current git branch is '$branch' (expected 'vps')." >&2
  fi

  if [[ ! -x "$ROOT/service/.venv/bin/uvicorn" ]]; then
    echo "ERROR: $ROOT/service/.venv not found. Run: bash scripts/vps-install.sh --no-systemd" >&2
    exit 1
  fi
  if [[ ! -f "$ROOT/service/.env" ]]; then
    echo "ERROR: $ROOT/service/.env missing. Copy service/.env.example or run scripts/vps-install.sh." >&2
    exit 1
  fi

  # Rotate any oversized (>5MB) service logs before starting
  local lf sz
  for lf in "$RUN_DIR"/vps-*.log; do
    if [[ -f "$lf" ]]; then
      sz="$(stat -c%s "$lf" 2>/dev/null || echo 0)"
      if (( sz > 5242880 )); then
        tail -c 262144 "$lf" > "${lf}.tmp" && mv -f "${lf}.tmp" "$lf"
      fi
    fi
  done

  echo "==> Launching iziWave VPS stack (branch: $branch)..."

  # 1. Main FastAPI service (--no-access-log keeps logs focused on warnings/errors)
  if is_running main; then
    echo "  [main]    already running (PID $(get_pid_label main))"
  else
    (
      cd "$ROOT/service"
      setsid nohup "$ROOT/service/.venv/bin/uvicorn" app.main:app --host 127.0.0.1 --port 9000 --no-access-log \
        </dev/null >"$RUN_DIR/vps-main.log" 2>&1 &
      echo $! > "$RUN_DIR/vps-main.pid"
    )
    echo "  [main]    started (PID $(cat "$RUN_DIR/vps-main.pid"))"
  fi

  # 2. Telegram Mini-App service (--no-access-log prevents 1s /api/push log bloat)
  if is_running miniapp; then
    echo "  [miniapp] already running (PID $(get_pid_label miniapp))"
  else
    (
      cd "$ROOT/service"
      setsid nohup "$ROOT/service/.venv/bin/uvicorn" app.miniapp:app --host 127.0.0.1 --port "$MINIAPP_PORT" --no-access-log \
        </dev/null >"$RUN_DIR/vps-miniapp.log" 2>&1 &
      echo $! > "$RUN_DIR/vps-miniapp.pid"
    )
    echo "  [miniapp] started (PID $(cat "$RUN_DIR/vps-miniapp.pid"))"
  fi

  # Wait for HTTP readiness
  for _ in $(seq 1 20); do
    if curl -fsS http://127.0.0.1:9000/health >/dev/null 2>&1 && \
       curl -fsS "http://127.0.0.1:${MINIAPP_PORT}/healthz" >/dev/null 2>&1; then
      break
    fi
    sleep 0.5
  done

  # 3. Host File Relay
  if is_running relay; then
    echo "  [relay]   already running (PID $(get_pid_label relay))"
  else
    setsid nohup "$ROOT/service/.venv/bin/python" "$ROOT/scripts/mt5_relay.py" \
      --prefix "$WINEPREFIX" --service http://127.0.0.1:9000 \
      </dev/null >"$RUN_DIR/vps-relay.log" 2>&1 &
    echo $! > "$RUN_DIR/vps-relay.pid"
    echo "  [relay]   started (PID $(cat "$RUN_DIR/vps-relay.pid"))"
  fi

  # 4. ngrok tunnel (optional; warns rather than blocking if unconfigured)
  local ngrok_bin=""
  ngrok_bin="$(detect_ngrok || true)"
  if is_running ngrok; then
    echo "  [ngrok]   already running (PID $(get_pid_label ngrok))"
  elif [[ -n "$ngrok_bin" && -n "${NGROK_DOMAIN:-}" && -n "${NGROK_AUTHTOKEN:-}" ]]; then
    NGROK_AUTHTOKEN="$NGROK_AUTHTOKEN" setsid nohup "$ngrok_bin" http \
      --url="$NGROK_DOMAIN" --inspect=false "http://127.0.0.1:${MINIAPP_PORT}" \
      </dev/null >"$RUN_DIR/vps-ngrok.log" 2>&1 &
    echo $! > "$RUN_DIR/vps-ngrok.pid"
    echo "  [ngrok]   started (PID $(cat "$RUN_DIR/vps-ngrok.pid")) -> https://${NGROK_DOMAIN}"
  else
    echo "  [ngrok]   skipped (missing binary, NGROK_DOMAIN, or NGROK_AUTHTOKEN)"
  fi

  # 5 & 6. MT5 Terminal + Read-Only Feed Bridge
  if [[ "$SKIP_MT5" -eq 1 ]]; then
    echo "  [mt5]     skipped (--skip-mt5)"
    echo "  [feed]    skipped (--skip-mt5)"
  else
    local mt5_exe="" wine_py=""
    mt5_exe="$(detect_mt5_exe || true)"
    wine_py="$(detect_wine_python || true)"

    if [[ "$RESTART_MT5" -eq 1 ]]; then
      stop_by_pidfile feed
      pkill -f "mt5_feed\.py" 2>/dev/null || true
      if is_running mt5; then
        WINEPREFIX="$WINEPREFIX" bash "$ROOT/scripts/stop-mt5.sh" || true
      fi
      rm -f "$RUN_DIR/vps-mt5.pid"
    fi

    local mt5_just_started=0
    if [[ -z "$mt5_exe" ]]; then
      echo "  [mt5]     WARNING: terminal64.exe not found in $WINEPREFIX" >&2
    elif is_running mt5; then
      echo "  [mt5]     already running (PID $(get_pid_label mt5))"
    else
      sync_ea_binary "$mt5_exe"
      local mt5_ini_win wine_bin
      mt5_ini_win="Z:$(printf '%s' "$ROOT/scripts/mt5-start.ini" | tr '/' '\\')"
      wine_bin="$(detect_wine_bin)"
      ensure_clean_wineserver "$wine_bin"
      local mt5_args=(/portable "/config:$mt5_ini_win")
      if [[ "${MT5_SKIP_UPDATE:-1}" != "0" ]]; then
        mt5_args+=(/skipupdate)
      fi
      DISPLAY="$DISP" WINEPREFIX="$WINEPREFIX" WINEDEBUG=-all \
        setsid nohup "$wine_bin" "$mt5_exe" "${mt5_args[@]}" \
        </dev/null >"$RUN_DIR/vps-mt5.log" 2>&1 &
      echo $! > "$RUN_DIR/vps-mt5.pid"
      echo "  [mt5]     started (PID $(cat "$RUN_DIR/vps-mt5.pid")) on DISPLAY=$DISP (${mt5_args[*]})"
      mt5_just_started=1
    fi

    if [[ -z "$wine_py" ]]; then
      echo "  [feed]    WARNING: Windows Python not found in $WINEPREFIX (Mini-App live charts unavailable)" >&2
    elif is_running feed; then
      echo "  [feed]    already running (PID $(get_pid_label feed))"
    else
      if [[ "$mt5_just_started" -eq 1 ]]; then
        sleep 5
      fi
      local feed_win wine_bin
      feed_win="Z:$(printf '%s' "$ROOT/bridge/mt5_feed.py" | tr '/' '\\')"
      wine_bin="$(detect_wine_bin)"
      DISPLAY="$DISP" WINEPREFIX="$WINEPREFIX" WINEDEBUG=-all \
        setsid nohup "$wine_bin" "$wine_py" "$feed_win" \
        </dev/null >"$RUN_DIR/vps-feed.log" 2>&1 &
      echo $! > "$RUN_DIR/vps-feed.pid"
      echo "  [feed]    started (PID $(cat "$RUN_DIR/vps-feed.pid"))"
    fi
  fi

  echo ""
  cmd_status
}

cmd_logs() {
  local use_sys_systemd=0
  if [[ -f /etc/systemd/system/iziwave-main.service ]] && command -v systemctl >/dev/null 2>&1; then
    use_sys_systemd=1
  fi

  if [[ "$use_sys_systemd" -eq 1 ]]; then
    if [[ "$need_py" -eq 1 ]]; then
      echo "    Restarting iziwave-main & iziwave-miniapp..."
      sudo systemctl restart iziwave-main.service iziwave-miniapp.service
    fi
    if [[ "$need_relay" -eq 1 ]]; then
      echo "    Restarting iziwave-relay..."
      sudo systemctl restart iziwave-relay.service
    fi
    if [[ "$need_mt5" -eq 1 ]]; then
      echo "    Syncing updated EA & gracefully restarting iziwave-mt5..."
      sudo systemctl restart iziwave-mt5.service
    fi
    if [[ "$need_feed" -eq 1 ]]; then
      echo "    Restarting iziwave-feed..."
      sudo systemctl restart iziwave-feed.service
    fi
    if [[ "$need_py$need_relay$need_feed$need_mt5" == "0000" ]]; then
      echo "    Static/docs/test changes only -> 0 restarts needed (live immediately)."
    fi
  elif use_systemd; then
    if [[ -n "$LOG_TARGET" ]]; then
      exec journalctl --user -u "iziwave-${LOG_TARGET}.service" -n 80 -f
    fi
    exec journalctl --user -u "iziwave-*.service" -n 80 -f
  fi
  if [[ -n "$LOG_TARGET" ]]; then
    local f="$RUN_DIR/vps-${LOG_TARGET}.log"
    if [[ ! -f "$f" ]]; then
      echo "Log not found: $f" >&2
      exit 1
    fi
    exec tail -f "$f"
  fi
  exec tail -f "$RUN_DIR"/vps-*.log
}

cmd_run_mt5() {
  local mt5_exe wine_bin
  mt5_exe="$(detect_mt5_exe || true)"
  if [[ -z "$mt5_exe" ]]; then
    echo "ERROR: terminal64.exe not found in $WINEPREFIX" >&2
    exit 1
  fi
  wine_bin="$(detect_wine_bin || true)"
  if [[ -z "$wine_bin" ]]; then
    echo "ERROR: wine binary not found" >&2
    exit 1
  fi
  ensure_clean_wineserver "$wine_bin"
  sync_ea_binary "$mt5_exe"
  local mt5_ini_path="$ROOT/scripts/mt5-start.ini"
  if [[ -n "${MT5_LOGIN:-}" && -n "${MT5_PASSWORD:-}" && -n "${MT5_SERVER:-}" ]]; then
    mkdir -p "$ROOT/.run"
    mt5_ini_path="$ROOT/.run/mt5-start.runtime.ini"
    (
      umask 077
      {
        printf '[Common]\nLogin=%s\nPassword=%s\nServer=%s\n\n' "$MT5_LOGIN" "$MT5_PASSWORD" "$MT5_SERVER"
        cat "$ROOT/scripts/mt5-start.ini"
      } > "$mt5_ini_path"
    )
    chmod 600 "$mt5_ini_path"
  fi
  local mt5_ini_win
  mt5_ini_win="Z:$(printf '%s' "$mt5_ini_path" | tr '/' '\\')"
  local mt5_args=(/portable "/config:$mt5_ini_win")
  if [[ "${MT5_SKIP_UPDATE:-1}" != "0" ]]; then
    mt5_args+=(/skipupdate)
  fi
  echo "Starting MT5 via $wine_bin (${mt5_args[*]})"
  exec env DISPLAY="$DISP" WINEPREFIX="$WINEPREFIX" WINEDEBUG=-all \
    "$wine_bin" "$mt5_exe" "${mt5_args[@]}"
}

cmd_snapshot_mt5() {
  local mt5_exe mt5_dir tag dst wine_bin wver
  mt5_exe="$(detect_mt5_exe || true)"
  if [[ -z "$mt5_exe" ]]; then
    echo "MT5 snapshot skipped: terminal64.exe not found in $WINEPREFIX" >&2
    return 1
  fi
  if [[ "$MT5_SNAPSHOT_ONLY_HEALTHY" -eq 1 ]]; then
    if ! is_running mt5 || ! mt5_heartbeat_is_fresh; then
      echo "MT5 snapshot skipped (--only-if-healthy: MT5 not live with fresh heartbeat)."
      return 0
    fi
  fi
  mt5_dir="$(dirname "$mt5_exe")"
  tag="$(detect_mt5_build_tag "$mt5_exe")"
  dst="$MT5_BIN_BACKUP_DIR/$tag"
  mkdir -p "$MT5_BIN_BACKUP_DIR"

  if [[ -f "$dst/terminal64.exe" ]] && cmp -s "$mt5_exe" "$dst/terminal64.exe"; then
    ln -sfn "$dst" "$MT5_BIN_BACKUP_DIR/latest"
    echo "MT5 binary snapshot already up to date: $tag"
    return 0
  fi

  mkdir -p "$dst"
  cp -f "$mt5_exe" "$dst/terminal64.exe"
  if [[ -f "$mt5_dir/metaeditor64.exe" ]]; then
    cp -f "$mt5_dir/metaeditor64.exe" "$dst/metaeditor64.exe"
  fi
  wine_bin="$(detect_wine_bin 2>/dev/null || true)"
  wver="$( [[ -n "$wine_bin" ]] && "$wine_bin" --version 2>/dev/null || echo unknown )"
  {
    echo "tag=$tag"
    echo "captured_at=$(date -Iseconds)"
    echo "wine=$wver ($wine_bin)"
    sha256sum "$dst/terminal64.exe"
    [[ -f "$dst/metaeditor64.exe" ]] && sha256sum "$dst/metaeditor64.exe"
  } > "$dst/metadata.txt"
  ln -sfn "$dst" "$MT5_BIN_BACKUP_DIR/latest"

  # Prune old snapshots, keeping the 3 most recent distinct builds
  local old_dirs
  old_dirs="$(ls -1dt "$MT5_BIN_BACKUP_DIR"/build-* 2>/dev/null | tail -n +4 || true)"
  if [[ -n "$old_dirs" ]]; then
    while IFS= read -r od; do
      [[ -n "$od" && -d "$od" ]] && rm -rf "$od"
    done <<< "$old_dirs"
  fi
  echo "MT5 binary snapshot saved: $dst"
}

cmd_rollback_mt5() {
  local mt5_exe mt5_dir
  mt5_exe="$(detect_mt5_exe || true)"
  if [[ -z "$mt5_exe" ]]; then
    echo "ERROR: terminal64.exe not found in $WINEPREFIX" >&2
    exit 1
  fi
  mt5_dir="$(dirname "$mt5_exe")"

  if [[ ! -d "$MT5_BIN_BACKUP_DIR" ]]; then
    echo "No MT5 binary snapshots found in $MT5_BIN_BACKUP_DIR." >&2
    echo "Run: bash scripts/vps-launch.sh snapshot-mt5" >&2
    exit 1
  fi

  local target_dir=""
  if [[ -n "$MT5_ROLLBACK_TARGET" ]]; then
    if [[ -d "$MT5_BIN_BACKUP_DIR/$MT5_ROLLBACK_TARGET" ]]; then
      target_dir="$MT5_BIN_BACKUP_DIR/$MT5_ROLLBACK_TARGET"
    else
      echo "Snapshot not found: $MT5_ROLLBACK_TARGET" >&2
      echo "Available snapshots:" >&2
      ls -1dt "$MT5_BIN_BACKUP_DIR"/build-* 2>/dev/null | xargs -r -n1 basename >&2 || true
      exit 1
    fi
  else
    # Pick the newest snapshot that differs from the currently installed terminal64.exe
    local cand
    while IFS= read -r cand; do
      [[ -f "$cand/terminal64.exe" ]] || continue
      if ! cmp -s "$mt5_exe" "$cand/terminal64.exe"; then
        target_dir="$cand"
        break
      fi
    done < <(ls -1dt "$MT5_BIN_BACKUP_DIR"/build-* 2>/dev/null || true)

    if [[ -z "$target_dir" ]]; then
      echo "Installed terminal64.exe already matches the only available snapshot(s):"
      ls -1dt "$MT5_BIN_BACKUP_DIR"/build-* 2>/dev/null | xargs -r -n1 basename || true
      return 0
    fi
  fi

  local tag
  tag="$(basename "$target_dir")"
  echo "==> Rolling back MT5 binaries to snapshot: $tag"
  local use_sys_systemd=0
  if [[ -f /etc/systemd/system/iziwave-main.service ]] && command -v systemctl >/dev/null 2>&1; then
    use_sys_systemd=1
  fi

  if [[ "$use_sys_systemd" -eq 1 ]]; then
    if [[ "$need_py" -eq 1 ]]; then
      echo "    Restarting iziwave-main & iziwave-miniapp..."
      sudo systemctl restart iziwave-main.service iziwave-miniapp.service
    fi
    if [[ "$need_relay" -eq 1 ]]; then
      echo "    Restarting iziwave-relay..."
      sudo systemctl restart iziwave-relay.service
    fi
    if [[ "$need_mt5" -eq 1 ]]; then
      echo "    Syncing updated EA & gracefully restarting iziwave-mt5..."
      sudo systemctl restart iziwave-mt5.service
    fi
    if [[ "$need_feed" -eq 1 ]]; then
      echo "    Restarting iziwave-feed..."
      sudo systemctl restart iziwave-feed.service
    fi
    if [[ "$need_py$need_relay$need_feed$need_mt5" == "0000" ]]; then
      echo "    Static/docs/test changes only -> 0 restarts needed (live immediately)."
    fi
  elif use_systemd; then
    systemctl --user stop iziwave-feed.service iziwave-mt5.service 2>/dev/null || true
  else
    stop_by_pidfile feed
    pkill -f "mt5_feed\.py" 2>/dev/null || true
    WINEPREFIX="$WINEPREFIX" bash "$ROOT/scripts/stop-mt5.sh" || true
  fi

  cp -f "$target_dir/terminal64.exe" "$mt5_exe"
  if [[ -f "$target_dir/metaeditor64.exe" ]]; then
    cp -f "$target_dir/metaeditor64.exe" "$mt5_dir/metaeditor64.exe"
  fi
  echo "Restored terminal64.exe from $tag. Restarting MT5 & feed..."

  local use_sys_systemd=0
  if [[ -f /etc/systemd/system/iziwave-main.service ]] && command -v systemctl >/dev/null 2>&1; then
    use_sys_systemd=1
  fi

  if [[ "$use_sys_systemd" -eq 1 ]]; then
    if [[ "$need_py" -eq 1 ]]; then
      echo "    Restarting iziwave-main & iziwave-miniapp..."
      sudo systemctl restart iziwave-main.service iziwave-miniapp.service
    fi
    if [[ "$need_relay" -eq 1 ]]; then
      echo "    Restarting iziwave-relay..."
      sudo systemctl restart iziwave-relay.service
    fi
    if [[ "$need_mt5" -eq 1 ]]; then
      echo "    Syncing updated EA & gracefully restarting iziwave-mt5..."
      sudo systemctl restart iziwave-mt5.service
    fi
    if [[ "$need_feed" -eq 1 ]]; then
      echo "    Restarting iziwave-feed..."
      sudo systemctl restart iziwave-feed.service
    fi
    if [[ "$need_py$need_relay$need_feed$need_mt5" == "0000" ]]; then
      echo "    Static/docs/test changes only -> 0 restarts needed (live immediately)."
    fi
  elif use_systemd; then
    systemctl --user start iziwave-mt5.service iziwave-feed.service
  else
    cmd_start
  fi
}

cmd_run_feed() {
  local wine_py wine_bin
  wine_py="$(detect_wine_python || true)"
  if [[ -z "$wine_py" ]]; then
    echo "ERROR: Windows Python not found in $WINEPREFIX" >&2
    exit 1
  fi
  wine_bin="$(detect_wine_bin || true)"
  if [[ -z "$wine_bin" ]]; then
    echo "ERROR: wine binary not found" >&2
    exit 1
  fi
  local feed_win
  feed_win="Z:$(printf '%s' "$ROOT/bridge/mt5_feed.py" | tr '/' '\\')"
  exec env DISPLAY="$DISP" WINEPREFIX="$WINEPREFIX" WINEDEBUG=-all \
    "$wine_bin" "$wine_py" "$feed_win"
}

cmd_install_systemd() {
  if ! command -v systemctl >/dev/null 2>&1 || ! systemctl --user status >/dev/null 2>&1; then
    echo "ERROR: systemctl --user is not available in this session." >&2
    exit 1
  fi
  mkdir -p "$SYSTEMD_USER_DIR"

  cat > "$SYSTEMD_USER_DIR/iziwave-main.service" <<EOF
[Unit]
Description=iziWave Main Trading Service (FastAPI :9000 + Telegram)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$ROOT/service
EnvironmentFile=$ROOT/service/.env
ExecStart=$ROOT/service/.venv/bin/uvicorn app.main:app --host 127.0.0.1 --port 9000 --no-access-log
Restart=always
RestartSec=3
TimeoutStopSec=5

[Install]
WantedBy=default.target
EOF

  cat > "$SYSTEMD_USER_DIR/iziwave-miniapp.service" <<EOF
[Unit]
Description=iziWave Telegram Mini-App Service (FastAPI :$MINIAPP_PORT)
After=network-online.target iziwave-main.service
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$ROOT/service
EnvironmentFile=$ROOT/service/.env
ExecStart=$ROOT/service/.venv/bin/uvicorn app.miniapp:app --host 127.0.0.1 --port $MINIAPP_PORT --no-access-log
Restart=always
RestartSec=3
TimeoutStopSec=5

[Install]
WantedBy=default.target
EOF

  cat > "$SYSTEMD_USER_DIR/iziwave-relay.service" <<EOF
[Unit]
Description=iziWave MT5 Host File Relay
After=iziwave-main.service

[Service]
Type=simple
WorkingDirectory=$ROOT
ExecStart=$ROOT/service/.venv/bin/python $ROOT/scripts/mt5_relay.py --prefix $WINEPREFIX --service http://127.0.0.1:9000
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
EOF

  local ngrok_bin=""
  ngrok_bin="$(detect_ngrok || true)"
  if [[ -n "$ngrok_bin" && -n "${NGROK_DOMAIN:-}" && -n "${NGROK_AUTHTOKEN:-}" ]]; then
    cat > "$SYSTEMD_USER_DIR/iziwave-ngrok.service" <<EOF
[Unit]
Description=iziWave Mini-App ngrok Tunnel
After=network-online.target iziwave-miniapp.service
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=$ROOT/service/.env
ExecStart=$ngrok_bin http --url=$NGROK_DOMAIN --inspect=false http://127.0.0.1:$MINIAPP_PORT
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
EOF
  fi

  if detect_mt5_exe >/dev/null 2>&1; then
    cat > "$SYSTEMD_USER_DIR/iziwave-mt5.service" <<EOF
[Unit]
Description=iziWave MetaTrader 5 Terminal (Wine)
After=iziwave-main.service iziwave-relay.service

[Service]
Type=simple
WorkingDirectory=$ROOT
Environment=DISPLAY=$DISP
Environment=WINEPREFIX=$WINEPREFIX
ExecStart=/bin/bash $ROOT/scripts/vps-launch.sh _run-mt5
ExecStop=/bin/bash $ROOT/scripts/stop-mt5.sh
KillMode=process
TimeoutStopSec=20
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
EOF
  fi

  if detect_wine_python >/dev/null 2>&1; then
    cat > "$SYSTEMD_USER_DIR/iziwave-feed.service" <<EOF
[Unit]
Description=iziWave MT5 Read-Only Live Feed Bridge
After=iziwave-miniapp.service iziwave-mt5.service

[Service]
Type=simple
WorkingDirectory=$ROOT
Environment=DISPLAY=$DISP
Environment=WINEPREFIX=$WINEPREFIX
ExecStartPre=/bin/sleep 4
ExecStart=/bin/bash $ROOT/scripts/vps-launch.sh _run-feed
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
EOF
  fi

  cat > "$SYSTEMD_USER_DIR/iziwave-backup.service" <<EOF
[Unit]
Description=iziWave Daily SQLite Backup

[Service]
Type=oneshot
WorkingDirectory=$ROOT
ExecStart=/bin/bash $ROOT/scripts/backup-data.sh
EOF

  cat > "$SYSTEMD_USER_DIR/iziwave-backup.timer" <<EOF
[Unit]
Description=Run iziWave Daily SQLite Backup at 03:30

[Timer]
OnCalendar=*-*-* 03:30:00
Persistent=true

[Install]
WantedBy=timers.target
EOF

  systemctl --user daemon-reload
  local enable_units=(iziwave-main.service iziwave-miniapp.service iziwave-relay.service iziwave-backup.timer)
  [[ -f "$SYSTEMD_USER_DIR/iziwave-ngrok.service" ]] && enable_units+=(iziwave-ngrok.service)
  [[ -f "$SYSTEMD_USER_DIR/iziwave-mt5.service" ]] && enable_units+=(iziwave-mt5.service)
  [[ -f "$SYSTEMD_USER_DIR/iziwave-feed.service" ]] && enable_units+=(iziwave-feed.service)
  systemctl --user enable "${enable_units[@]}"
  systemctl --user start iziwave-backup.timer

  # Remove legacy cron watchdog & backup entries so cron never conflicts with systemd
  if command -v crontab >/dev/null 2>&1; then
    local cur cleaned
    cur="$(crontab -l 2>/dev/null || true)"
    cleaned="$(printf '%s\n' "$cur" | grep -v '# iziwave-watchdog' | grep -v '# iziwave-backup' || true)"
    if [[ "$cur" != "$cleaned" ]]; then
      if [[ -n "$cleaned" ]]; then
        printf '%s\n' "$cleaned" | crontab -
      else
        crontab -r 2>/dev/null || true
      fi
      echo "Removed legacy izigold cron entries (replaced by systemd --user + iziwave-backup.timer)."
    fi
  fi

  if command -v loginctl >/dev/null 2>&1; then
    local ling
    ling="$(loginctl show-user "$(whoami)" -p Linger --value 2>/dev/null || true)"
    if [[ "$ling" != "yes" ]]; then
      echo "TIP: enable boot auto-start without login: sudo loginctl enable-linger $(whoami)"
    fi
  fi
  echo "Installed & enabled systemd --user units in $SYSTEMD_USER_DIR."
}

cmd_update() {
  echo "==> [1/4] Backing up SQLite database..."
  bash "$ROOT/scripts/backup-data.sh" || true

  local branch old_head new_head changed
  branch="$(git -C "$ROOT" branch --show-current 2>/dev/null || echo vps)"
  old_head="$(git -C "$ROOT" rev-parse HEAD)"
  echo "==> [2/4] Pulling latest '$branch' from origin..."
  git -C "$ROOT" pull --ff-only origin "$branch"
  new_head="$(git -C "$ROOT" rev-parse HEAD)"

  if [[ "$old_head" == "$new_head" ]]; then
    echo "Already up to date at $(git -C "$ROOT" rev-parse --short HEAD)."
    cmd_status
    return 0
  fi

  changed="$(git -C "$ROOT" diff --name-only "$old_head" "$new_head")"
  echo "==> [3/4] Changed files:"
  printf '  %s\n' $changed

  if printf '%s\n' "$changed" | grep -q '^service/requirements\.txt$'; then
    echo "    requirements.txt changed -> installing Python dependencies..."
    "$ROOT/service/.venv/bin/pip" install -q -r "$ROOT/service/requirements.txt"
  fi

  echo "==> [4/4] Applying selective service restarts..."
  local need_py=0 need_relay=0 need_feed=0 need_mt5=0
  printf '%s\n' "$changed" | grep -qE '^(service/app/.*\.py|config/.*\.json)$' && need_py=1
  printf '%s\n' "$changed" | grep -q '^scripts/mt5_relay\.py$' && need_relay=1
  printf '%s\n' "$changed" | grep -q '^bridge/mt5_feed\.py$' && need_feed=1
  printf '%s\n' "$changed" | grep -qE '^mt5/(Experts/iziWave\.ex5|Templates/iziWave\.tpl)$' && need_mt5=1

  local use_sys_systemd=0
  if [[ -f /etc/systemd/system/iziwave-main.service ]] && command -v systemctl >/dev/null 2>&1; then
    use_sys_systemd=1
  fi

  if [[ "$use_sys_systemd" -eq 1 ]]; then
    if [[ "$need_py" -eq 1 ]]; then
      echo "    Restarting iziwave-main & iziwave-miniapp..."
      sudo systemctl restart iziwave-main.service iziwave-miniapp.service
    fi
    if [[ "$need_relay" -eq 1 ]]; then
      echo "    Restarting iziwave-relay..."
      sudo systemctl restart iziwave-relay.service
    fi
    if [[ "$need_mt5" -eq 1 ]]; then
      echo "    Syncing updated EA & gracefully restarting iziwave-mt5..."
      sudo systemctl restart iziwave-mt5.service
    fi
    if [[ "$need_feed" -eq 1 ]]; then
      echo "    Restarting iziwave-feed..."
      sudo systemctl restart iziwave-feed.service
    fi
    if [[ "$need_py$need_relay$need_feed$need_mt5" == "0000" ]]; then
      echo "    Static/docs/test changes only -> 0 restarts needed (live immediately)."
    fi
  elif use_systemd; then
    if [[ "$need_py" -eq 1 ]]; then
      echo "    Restarting iziwave-main & iziwave-miniapp..."
      systemctl --user restart iziwave-main.service iziwave-miniapp.service
    fi
    if [[ "$need_relay" -eq 1 ]]; then
      echo "    Restarting iziwave-relay..."
      systemctl --user restart iziwave-relay.service
    fi
    if [[ "$need_mt5" -eq 1 ]]; then
      echo "    Syncing updated EA & gracefully restarting iziwave-mt5..."
      systemctl --user restart iziwave-mt5.service
    fi
    if [[ "$need_feed" -eq 1 ]]; then
      echo "    Restarting iziwave-feed..."
      systemctl --user restart iziwave-feed.service
    fi
    if [[ "$need_py$need_relay$need_feed$need_mt5" == "0000" ]]; then
      echo "    Static/docs/test changes only -> 0 restarts needed (live immediately)."
    fi
  else
    if [[ "$need_py$need_relay$need_feed$need_mt5" != "0000" ]]; then
      cmd_stop
      cmd_start
      return 0
    fi
  fi

  sleep 2
  echo ""
  cmd_status
}

cmd_watchdog() {
  local need_recover=0
  local name
  for name in main miniapp relay mt5 feed; do
    if [[ "$SKIP_MT5" -eq 1 && ( "$name" == "mt5" || "$name" == "feed" ) ]]; then
      continue
    fi
    if ! is_running "$name"; then
      echo "$(date -Iseconds) [watchdog] $name is DOWN — recovering" >> "$RUN_DIR/vps-watchdog.log"
      need_recover=1
    fi
  done
  if [[ -n "${NGROK_DOMAIN:-}" && -n "${NGROK_AUTHTOKEN:-}" ]] && ! is_running ngrok; then
    echo "$(date -Iseconds) [watchdog] ngrok is DOWN — recovering" >> "$RUN_DIR/vps-watchdog.log"
    need_recover=1
  fi
  if [[ "$need_recover" -eq 1 ]]; then
    cmd_start >> "$RUN_DIR/vps-watchdog.log" 2>&1
  fi
}

cmd_install_watchdog() {
  if ! command -v crontab >/dev/null 2>&1; then
    echo "ERROR: crontab not found on this host." >&2
    exit 1
  fi
  local wd_line="*/2 * * * * DISPLAY=$DISP WINEPREFIX=$WINEPREFIX bash $ROOT/scripts/vps-launch.sh watchdog # iziwave-watchdog"
  local bk_line="30 3 * * * bash $ROOT/scripts/backup-data.sh >/dev/null 2>&1 # iziwave-backup"
  local cur
  cur="$(crontab -l 2>/dev/null || true)"
  cur="$(printf '%s\n' "$cur" | grep -v '# iziwave-watchdog' | grep -v '# iziwave-backup' || true)"
  {
    [[ -n "$cur" ]] && printf '%s\n' "$cur"
    printf '%s\n' "$wd_line"
    printf '%s\n' "$bk_line"
  } | crontab -
  echo "Installed iziWave cron jobs (2-min watchdog + daily 03:30 DB backup)."
  crontab -l | grep -E 'iziwave-(watchdog|backup)'
}

case "$CMD" in
  start)            cmd_start ;;
  stop)             cmd_stop ;;
  restart)          cmd_stop; cmd_start ;;
  status)           cmd_status ;;
  logs)             cmd_logs ;;
  update)           cmd_update ;;
  install-systemd)  cmd_install_systemd ;;
  snapshot-mt5)     cmd_snapshot_mt5 ;;
  rollback-mt5)     cmd_rollback_mt5 ;;
  _run-mt5)         cmd_run_mt5 ;;
  _run-feed)        cmd_run_feed ;;
  watchdog)         cmd_watchdog ;;
  install-watchdog) cmd_install_watchdog ;;
esac
