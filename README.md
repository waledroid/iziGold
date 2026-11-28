# iziGold (`vps` branch)

Minimal, production-oriented **Linux VPS** deployment of **iziGold** (`XAUUSD` + `BTCUSD`) — running **natively with Python `.venv` + `systemd` + Wine MT5**, with **no Docker, no PyTorch/Chronos, no DeepSeek/external AI, no backtesting engine, no `matplotlib` PNG snapshots, and no PDF manual tooling**.

---

## What's Included on `vps`

- **MT5 Execution Engine (`mt5/`):** **`XauAssistant.mq5` / `XauAssistant.ex5`** + `XauMaintenance.mq5` + `config/strategy.json` (fail-open local execution inside MT5).
- **Main Service (`127.0.0.1:9000`):** FastAPI + SQLite EA API, web dashboard, Telegram bot control & text-only trade alerts, lightweight `FORECASTER=rules` (or `fake`).
- **Telegram Mini-App (`127.0.0.1:9101`):** Live interactive TradingView-style charts, S/R walls, trade markers, and owner dock — powered by `bridge/mt5_feed.py` + Cloudflare Tunnel (`cloudflared`).
- **Linux/Wine Host Relay (`scripts/mt5_relay.py`):** File-relay bridge (`MQL5/Files/xau_relay_req.json` ↔ `127.0.0.1:9000`, bypassing Wine's non-persistent WebRequest allowlist) + Algo Trading auto-recovery watchdog.
- **Native `systemd` Units (`deploy/systemd/`):** `izigold-xvfb`, `izigold-main`, `izigold-miniapp`, `izigold-relay`, `izigold-mt5`, `izigold-feed`, and optional `izigold-tunnel`.

## Removed vs `main`

- Docker Compose / Dockerfile (`compose.yaml`, `service/Dockerfile`)
- PyTorch / Chronos / DeepSeek supervisory agent (`requirements-model.txt`, `agent*.py`)
- In-app backtesting & offline research scripts (`backtest*`, `monte_carlo.py`, `scripts/backtest*.py`, `scripts/backfill_*.py`)
- `matplotlib` PNG chart rendering (`render.py`) & `reportlab` PDF manual (`build_manual.py`, `izi_manual.pdf`) — live charts are served by the Telegram Mini-App
- Unused EAs (`iziBot.*`, `LabBot.*`, `TradeManagerLegacy.mqh`)

---

## Quick Start on Ubuntu / Debian VPS

### 1. Prerequisites
- Python 3.11+ (`python3-venv`), `xvfb`, `wine` (with MT5 installed under `~/.mt5` and Windows Python + `MetaTrader5` package inside `~/.mt5` for `bridge/mt5_feed.py`), and optionally `cloudflared`.

### 2. Bootstrap Environment & `systemd` Units
```bash
bash scripts/vps-install.sh
```
This script:
1. Creates `service/.venv` and installs minimal `service/requirements.txt` (no `torch`/`matplotlib`/`reportlab`).
2. Copies `service/.env.example` → `service/.env` if missing and generates `FEED_KEY` if empty.
3. Copies `mt5/Experts/XauAssistant.ex5`, `mt5/Include/`, `mt5/Scripts/`, and `mt5/Templates/` into your Wine MT5 data directory (when detected).
4. Renders `deploy/systemd/*.service` into `/etc/systemd/system/` (with `sudo`) and reloads `systemd`.

### 3. Configure `service/.env`
Edit `service/.env`:
- Set `TELEGRAM_BOT_TOKEN` and `TELEGRAM_CHAT_ID`
- Keep `FORECASTER=rules` (or `fake`)
- Set `MINIAPP_PUBLIC_URL` to your Cloudflare Tunnel HTTPS URL

### 4. Start Services
```bash
sudo systemctl enable --now \
  izigold-xvfb \
  izigold-main \
  izigold-miniapp \
  izigold-relay \
  izigold-mt5 \
  izigold-feed \
  izigold-tunnel
```

Check status & logs:
```bash
systemctl status izigold-main izigold-miniapp izigold-relay izigold-mt5 izigold-feed
journalctl -u izigold-main -u izigold-relay -f
```

---

## Backup & Verification

- **Online SQLite backup** (writes to `./backups/`):
  ```bash
  bash scripts/backup-data.sh
  ```
- **Run fast test suite:**
  ```bash
  cd service && FORECASTER=fake .venv/bin/pytest -q
  ```
