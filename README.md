# iziGold

Multi-asset MetaTrader 5 trading assistant and operations platform (`XAUUSD` and `BTCUSD`). The MT5 Expert Advisor (`iziBot`) handles signal evaluation, order execution, and risk controls locally on the terminal, while a containerized FastAPI + SQLite service provides a live web dashboard, Telegram remote control, Telegram Mini-App, trade/signal logging, and optional AI signal grading.

---

## Architecture

- **`mt5/` — MetaTrader 5 Expert Advisor (`iziBot`) & maintenance scripts**
  - Runs directly inside MT5 (native Windows or Linux under Wine).
  - Evaluates the configured strategy locally and executes fail-open (if the backend service is unreachable, the EA continues operating).
  - Sends 1-second heartbeats, bar updates, and trade events to the backend service.
- **`service/` — FastAPI + SQLite backend & UI (`main` and `miniapp`)**
  - `main` (`127.0.0.1:9000`): EA API, live web dashboard, onboarding UI, SQLite state, Telegram bot, and optional AI grading/supervisory agent.
  - `miniapp` (`127.0.0.1:9101`): Live chart feed and Telegram Mini-App interface.
- **`scripts/mt5_relay.py` — Host file-relay & Algo Trading watchdog**
  - Bridges `MQL5/Files/xau_relay_req*.json` ↔ `http://127.0.0.1:9000` over a normal host socket so Wine MT5 does not depend on a persistent WebRequest allowlist.
  - Automatically keeps MT5's **Algo Trading** toggle enabled whenever execution mode is `auto` and entries are not paused via the web app or Telegram.
- **`bridge/mt5_feed.py` — Read-only MT5 market feed**
  - Streams live prices/candles from the running MT5 terminal to the mini-app; never places orders.
- **`launch.py` — Cross-platform staged launcher**
  - Bootstraps environment files, starts Docker Compose, detects/installs/compiles MT5 EA sources, starts the host feed bridge and file relay, and verifies EA health.

---

## Quick Start

### Prerequisites
- **Windows:** Git, Docker Desktop, Python 3, MetaTrader 5 (logged into your broker account with `XAUUSD` and `BTCUSD` enabled in Market Watch).
- **Linux:** Git, Docker, Python 3, Wine (`~/.mt5` prefix by default), MetaTrader 5 installed in the Wine prefix.

### Launch Everything
```bash
# Linux
python3 launch.py

# Windows
py -3 launch.py
```

Useful launcher flags:
- `--dry-run` — preview actions without modifying the host
- `--no-install` — skip package installation
- `--skip-mt5` — start Docker services only
- `--restart-mt5` — gracefully stop and relaunch MT5 with the startup profile
- `--install-model` — include Torch/Chronos model dependencies in the Docker build
- `--stop` — gracefully stop MT5 and shut down Docker services

### Configure Onboarding & Integrations
1. Open **`http://127.0.0.1:9000/onboarding`** (or edit `service/.env` directly) to configure:
   - Telegram bot token and chat ID
   - Optional `ngrok` or Cloudflare tunnel settings for the Telegram Mini-App
   - Risk, execution mode, and asset preferences
2. For lightweight local runs without downloading ML model weights, keep `FORECASTER=fake` in `service/.env`.

---

## Docker Services

Docker runs only the Linux backend services (`main`, `miniapp`, and optional tunnel profiles) while MT5 and the host bridges run on the host OS:

```bash
cp service/.env.example service/.env
docker compose up -d --build
docker compose ps
```

- Published host-local ports: `127.0.0.1:9000` (`main`) and `127.0.0.1:9101` (`miniapp`).
- Persistent SQLite database and rendered trade charts are stored in the `xau-data` Docker volume.
- Optional tunnel startup (after configuring credentials):
  ```bash
  docker compose --profile tunnel up -d
  ```
- Stop the stack:
  ```bash
  docker compose down
  ```

---

## Remote Control & Web Dashboard

- **Web Dashboard (`http://127.0.0.1:9000/`):** Live multi-asset chart, account equity/balance/drawdown telemetry, open positions, trade history, signal log, and runtime controls (`AUTO` / `MANUAL` mode, strategy lane switching, risk parameters).
- **Telegram Bot & Mini-App:** Live status (`/status`), execution mode switching, per-symbol pause/resume (`PLAY` / `STOP`), manual trade/close controls, and execution alerts with chart snapshots.
- **Algo Trading Protection:** MT5's **Algo Trading** button is automatically kept ON by `launch.py` and `scripts/mt5_relay.py` unless you explicitly switch to `MANUAL` mode or pause entries from the web app or Telegram.

---

## Backup & Maintenance

Create a consistent SQLite backup from the live Docker volume (stored in `backups/`, git-ignored):
```bash
bash scripts/backup-data.sh
```

Reset a tripped kill switch in MT5 after reviewing account state:
- Run `mt5/Scripts/XauMaintenance.mq5` in MT5 with `ResetKillSwitch = true` to clear the `KILL` global variable and reseed the high-water mark to current equity.

---

## Tests

```bash
cd service && FORECASTER=fake .venv/bin/pytest -q   # fast test suite
cd service && pytest -m slow                        # real model inference tests
```

---

## Troubleshooting

- **EA Disconnected / Heartbeat stale:** Ensure `scripts/mt5_relay.py` is running (`python3 launch.py` starts it automatically) and MT5 has the `iziBot` EA attached to `XAUUSD` and `BTCUSD` charts.
- **WebRequest error `4014`:** On native Windows, add `http://127.0.0.1:9000` under `Tools > Options > Expert Advisors > Allow WebRequest for listed URL` and exit MT5 cleanly so `Config/settings.ini` flushes. Under Wine, the file relay (`scripts/mt5_relay.py`) bypasses WebRequest automatically.
- **Orders refused (`auto trading disabled by client`):** Ensure the `mt5_relay.py` host process is running and that execution mode is `AUTO` (not `MANUAL` or paused).
- **Wine display scaling issues:** Adjust DPI or virtual desktop settings via `WINEPREFIX=~/.mt5 winecfg` and restart MT5.
