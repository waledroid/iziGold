#!/usr/bin/env bash
set -euo pipefail

# Native Linux launcher for iziGold (vps branch).
# Usage:
#   vps-launch.sh [start|stop|restart|status|logs [name]] [--skip-mt5] [--restart-mt5]

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN_DIR="$ROOT/.run"
mkdir -p "$RUN_DIR"

CMD="start"
SKIP_MT5=0
RESTART_MT5=0
LOG_TARGET=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    start|stop|restart|status|logs|watchdog|install-watchdog)
      CMD="$1"
      shift
      if [[ "$CMD" == "logs" && $# -gt 0 && "${1:0:1}" != "-" ]]; then
        LOG_TARGET="$1"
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
    -h|--help)
      cat <<'EOF'
Usage: izivps [start|stop|restart|status|logs [service]] [--skip-mt5] [--restart-mt5]

Commands:
  start          Start all vps-branch services (default; skips already running ones)
  stop           Stop all vps-branch services (gracefully closes MT5 via stop-mt5.sh)
  restart        Stop then start all services
  status            Show process status and live /health + /healthz checks
  logs [name]       Tail logs (main|miniapp|relay|ngrok|mt5|feed, or all if omitted)
  watchdog          Check health and auto-restart any crashed service(s)
  install-watchdog  Install idempotent cron jobs (2m watchdog + daily DB backup)

Flags:
  --skip-mt5     Do not start Wine MT5 terminal or MT5 feed bridge
  --restart-mt5  Gracefully restart MT5 and feed bridge before starting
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
DISP="${DISPLAY:-:0}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
if [[ -z "${XAUTHORITY:-}" ]]; then
  _xauth_cand="$(ls -t "$XDG_RUNTIME_DIR"/.mutter-Xwaylandauth.* "$XDG_RUNTIME_DIR"/gdm/Xauthority "$HOME/.Xauthority" 2>/dev/null | head -n 1 || true)"
  if [[ -n "$_xauth_cand" ]]; then
    export XAUTHORITY="$_xauth_cand"
  fi
fi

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
  if [[ -f "$ROOT/mt5/Experts/XauAssistant.ex5" && -d "$mt5_dir/MQL5/Experts" ]]; then
    if ! cmp -s "$ROOT/mt5/Experts/XauAssistant.ex5" "$mt5_dir/MQL5/Experts/XauAssistant.ex5" 2>/dev/null; then
      cp -f "$ROOT/mt5/Experts/XauAssistant.ex5" "$mt5_dir/MQL5/Experts/"
      cp -f "$ROOT/mt5/Experts/XauAssistant.mq5" "$mt5_dir/MQL5/Experts/"
      cp -rf "$ROOT/mt5/Include/XauAssistant" "$mt5_dir/MQL5/Include/"
      echo "Synced updated XauAssistant.ex5 into Wine MT5."
    fi
  fi
  if [[ -f "$ROOT/mt5/Templates/XauAssistant.tpl" ]]; then
    for tdir in "$mt5_dir/MQL5/Profiles/Templates" "$mt5_dir/Profiles/Templates"; do
      if [[ -d "$tdir" ]]; then
        cp -f "$ROOT/mt5/Templates/XauAssistant.tpl" "$tdir/XauAssistant.tpl" 2>/dev/null || true
        cp -f "$ROOT/mt5/Templates/XauAssistant.tpl" "$tdir/default.tpl" 2>/dev/null || true
        rm -f "$tdir/iziBot.tpl" 2>/dev/null || true
      fi
    done
    rm -f "$mt5_dir/MQL5/Experts/iziBot.tpl" 2>/dev/null || true
  fi
}

cmd_status() {
  local branch
  branch="$(git -C "$ROOT" branch --show-current 2>/dev/null || echo unknown)"
  echo "=== iziGold VPS Status (branch: $branch) ==="
  local name pid
  for name in main miniapp relay ngrok mt5 feed; do
    if is_running "$name"; then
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
  fi
}

cmd_stop() {
  echo "==> Stopping iziGold VPS stack..."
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

  echo "==> Launching iziGold VPS stack (branch: $branch)..."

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
      local mt5_ini_win
      mt5_ini_win="Z:$(printf '%s' "$ROOT/scripts/mt5-start.ini" | tr '/' '\\')"
      DISPLAY="$DISP" WINEPREFIX="$WINEPREFIX" WINEDEBUG=-all \
        setsid nohup /usr/bin/wine "$mt5_exe" /portable "/config:$mt5_ini_win" \
        </dev/null >"$RUN_DIR/vps-mt5.log" 2>&1 &
      echo $! > "$RUN_DIR/vps-mt5.pid"
      echo "  [mt5]     started (PID $(cat "$RUN_DIR/vps-mt5.pid")) on DISPLAY=$DISP"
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
      local feed_win
      feed_win="Z:$(printf '%s' "$ROOT/bridge/mt5_feed.py" | tr '/' '\\')"
      DISPLAY="$DISP" WINEPREFIX="$WINEPREFIX" WINEDEBUG=-all \
        setsid nohup /usr/bin/wine "$wine_py" "$feed_win" \
        </dev/null >"$RUN_DIR/vps-feed.log" 2>&1 &
      echo $! > "$RUN_DIR/vps-feed.pid"
      echo "  [feed]    started (PID $(cat "$RUN_DIR/vps-feed.pid"))"
    fi
  fi

  echo ""
  cmd_status
}

cmd_logs() {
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
  local wd_line="*/2 * * * * DISPLAY=$DISP WINEPREFIX=$WINEPREFIX bash $ROOT/scripts/vps-launch.sh watchdog # izigold-watchdog"
  local bk_line="30 3 * * * bash $ROOT/scripts/backup-data.sh >/dev/null 2>&1 # izigold-backup"
  local cur
  cur="$(crontab -l 2>/dev/null || true)"
  cur="$(printf '%s\n' "$cur" | grep -v '# izigold-watchdog' | grep -v '# izigold-backup' || true)"
  {
    [[ -n "$cur" ]] && printf '%s\n' "$cur"
    printf '%s\n' "$wd_line"
    printf '%s\n' "$bk_line"
  } | crontab -
  echo "Installed iziGold cron jobs (2-min watchdog + daily 03:30 DB backup)."
  crontab -l | grep -E 'izigold-(watchdog|backup)'
}

case "$CMD" in
  start)            cmd_start ;;
  stop)             cmd_stop ;;
  restart)          cmd_stop; cmd_start ;;
  status)           cmd_status ;;
  logs)             cmd_logs ;;
  watchdog)         cmd_watchdog ;;
  install-watchdog) cmd_install_watchdog ;;
esac
