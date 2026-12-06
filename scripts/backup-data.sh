#!/usr/bin/env bash
set -euo pipefail

# Creates a consistent online SQLite backup from the native Linux VPS database.
# Backups are written to ./backups/ with 0600 permissions.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="$ROOT/service/.env"

DB_REL="xau_assistant.db"
if [[ -f "$ENV_FILE" ]]; then
  ENV_DB="$(grep -E '^DB_PATH=' "$ENV_FILE" | tail -n 1 | cut -d= -f2- | tr -d '"' | tr -d "'" || true)"
  if [[ -n "$ENV_DB" ]]; then
    DB_REL="$ENV_DB"
  fi
fi

if [[ "$DB_REL" = /* ]]; then
  SRC_DB="$DB_REL"
else
  SRC_DB="$ROOT/service/$DB_REL"
fi

if [[ ! -f "$SRC_DB" ]]; then
  echo "Database not found at $SRC_DB" >&2
  exit 1
fi

STAMP="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$ROOT/backups"
TARGET="$ROOT/backups/xau-assistant-$STAMP.db"

PY_BIN="$ROOT/service/.venv/bin/python"
[[ -x "$PY_BIN" ]] || PY_BIN="python3"

"$PY_BIN" - "$SRC_DB" "$TARGET" <<'PY'
import sqlite3, sys
src = sqlite3.connect(sys.argv[1])
dst = sqlite3.connect(sys.argv[2])
with dst:
    src.backup(dst)
dst.close()
src.close()
PY

chmod 600 "$TARGET"
printf 'Backup created: %s\n' "$TARGET"

# Also snapshot known-good MT5 binaries when MT5 is live with a fresh heartbeat
if [[ -x "$ROOT/scripts/vps-launch.sh" ]] || [[ -f "$ROOT/scripts/vps-launch.sh" ]]; then
  bash "$ROOT/scripts/vps-launch.sh" snapshot-mt5 --only-if-healthy || true
fi
