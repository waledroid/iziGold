#!/usr/bin/env python3
"""Host-side file relay for the MT5 EA (Linux/Wine).

WHY THIS EXISTS
MT5's WebRequest allowlist is GUI-only and, under Wine, does not survive a
restart (proved 2026-09-23 — startup ini keys, terminal.ini/common.ini
[Experts] and a settings.ini snapshot all failed). So the EA is given a second
transport: it writes each request into its own file sandbox
(`MQL5/Files/xau_relay_req.json`) and this process — a normal host process, not
subject to WebRequest — forwards it to the service over an ordinary socket and
writes the reply to `MQL5/Files/xau_relay_resp.json`.

The sandbox lives inside the Wine prefix, which the Linux host can read and
write directly, so this needs no Windows Python and nothing installed in Wine.

Wire format (line-based, so the EA never parses nested JSON):
    request : {"id":N,"method":"POST","path":"/heartbeat","body":{...}}
              or {...,"body_b64":"<base64, for binary e.g. a screenshot>"}
    response: "<id> <status>\\n<raw body, single line>\\n"
"""

from __future__ import annotations

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
import json
import os
import platform
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

RELAY_REQ = "xau_relay_req.json"
RELAY_RESP = "xau_relay_resp.json"
POLL_S = 0.05
ALGO_CMD_ID = 32851  # MT5 Standard toolbar "Algo Trading" button
HEAL_COOLDOWN_S = 15.0
FALLBACK_POLL_S = 30.0

_HEAL_LOCK = threading.Lock()
_LAST_HEAL_TS = 0.0
_HEAL_IN_FLIGHT = False

_WIN32_ENSURE_ALGO_SCRIPT = f"""
import ctypes
from ctypes import wintypes
user32 = ctypes.windll.user32
hwnd = user32.FindWindowW("MetaQuotes::MetaTrader::5.00", None)
if not hwnd:
    raise SystemExit(2)
WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
tb_hwnd = None
def cb(c, lp):
    global tb_hwnd
    cls = ctypes.create_unicode_buffer(256)
    user32.GetClassNameW(c, cls, 256)
    txt = ctypes.create_unicode_buffer(256)
    user32.GetWindowTextW(c, txt, 256)
    if cls.value == "ToolbarWindow32" and txt.value == "Standard":
        tb_hwnd = c
        return False
    return True
user32.EnumChildWindows(hwnd, WNDENUMPROC(cb), 0)
if not tb_hwnd:
    raise SystemExit(3)
TB_ISBUTTONCHECKED = 0x040A
WM_COMMAND = 0x0111
checked = user32.SendMessageW(tb_hwnd, TB_ISBUTTONCHECKED, {ALGO_CMD_ID}, 0)
if checked == 0:
    user32.PostMessageW(hwnd, WM_COMMAND, {ALGO_CMD_ID}, 0)
    print("toggled_on")
else:
    print("already_on")
""".strip()


def _find_wine_python(prefix: Path) -> Path | None:
    for candidate in (
        prefix / "drive_c" / "Program Files" / "Python312" / "python.exe",
        prefix / "drive_c" / "Program Files" / "Python311" / "python.exe",
    ):
        if candidate.is_file():
            return candidate
    for found in sorted((prefix / "drive_c").glob("Program Files/Python*/python.exe")):
        if found.is_file():
            return found
    return None


def ensure_algo_trading(prefix: Path) -> str | None:
    """Ensure MT5's Algo Trading toolbar button is checked (ON).

    Returns 'toggled_on', 'already_on', or None on failure/not-running.
    """
    try:
        if platform.system() == "Windows":
            cmd = [sys.executable, "-c", _WIN32_ENSURE_ALGO_SCRIPT]
            env = None
        else:
            py = _find_wine_python(prefix)
            if py is None:
                return None
            cmd = ["wine", str(py), "-c", _WIN32_ENSURE_ALGO_SCRIPT]
            env = dict(os.environ)
            env["WINEPREFIX"] = str(prefix)
            env.setdefault("WINEDEBUG", "-all")
        res = subprocess.run(cmd, capture_output=True, text=True, env=env, timeout=10)
        if res.returncode == 0:
            out = res.stdout.strip().splitlines()
            return out[-1].strip() if out else None
    except Exception:
        pass
    return None


def _maybe_heal_algo_trading(prefix: Path) -> None:
    """Asynchronously re-enable MT5 Algo Trading with a cooldown."""
    global _LAST_HEAL_TS, _HEAL_IN_FLIGHT
    now = time.monotonic()
    with _HEAL_LOCK:
        if _HEAL_IN_FLIGHT or (now - _LAST_HEAL_TS) < HEAL_COOLDOWN_S:
            return
        _LAST_HEAL_TS = now
        _HEAL_IN_FLIGHT = True

    def _run() -> None:
        global _HEAL_IN_FLIGHT
        try:
            result = ensure_algo_trading(prefix)
            if result == "toggled_on":
                print("mt5_relay: Algo Trading was OFF while auto mode active — re-enabled MT5 Algo Trading",
                      flush=True)
        finally:
            with _HEAL_LOCK:
                _HEAL_IN_FLIGHT = False

    threading.Thread(target=_run, daemon=True).start()


def acquire_lock(root: Path) -> bool:
    """One relay per machine. O_EXCL is atomic, so a duplicate start loses.

    A lock left by a hard kill would block restarts forever, so the PID inside
    is checked for liveness and a stale lock is replaced."""
    lock = root / ".run" / "mt5-relay.lock"
    lock.parent.mkdir(parents=True, exist_ok=True)
    if lock.exists():
        try:
            pid = int(lock.read_text().strip() or "0")
            if pid > 0:
                os.kill(pid, 0)          # POSIX: raises if not alive
                return False             # a live relay already owns it
        except (OSError, ValueError):
            pass                         # stale or unreadable -> take it over
    try:
        fd = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
    except FileExistsError:
        try:
            lock.unlink()
            fd = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        except OSError:
            return False
    os.write(fd, str(os.getpid()).encode())
    os.close(fd)
    return True


def files_dir(prefix: Path) -> Path | None:
    """The EA's sandbox: <data path>/MQL5/Files inside the Wine prefix."""
    for candidate in sorted(prefix.glob("drive_c/**/MQL5/Files")):
        if candidate.is_dir():
            return candidate
    return None


def feed_key(service_env: Path) -> str:
    try:
        for line in service_env.read_text(encoding="utf-8-sig").splitlines():
            if line.startswith("FEED_KEY="):
                return line.split("=", 1)[1].strip().strip("\"'")
    except OSError:
        pass
    return ""


def call(service: str, key: str, method: str, path: str, body, body_b64) -> tuple:
    """Returns (status, body_text); status 0 means it never reached the service."""
    headers = {"X-Feed-Key": key}
    data = None
    try:
        if body_b64:
            data = base64.b64decode(body_b64)
            headers["Content-Type"] = "application/octet-stream"
        elif body is not None:
            data = json.dumps(body, separators=(",", ":")).encode()
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(service + path, data=data, headers=headers,
                                     method=method.upper())
        with urllib.request.urlopen(req, timeout=15) as resp:
            return resp.status, resp.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as exc:
        try:
            return exc.code, exc.read().decode("utf-8", "replace")
        except Exception:
            return exc.code, ""
    except Exception:
        return 0, ""


def _should_auto_enable_algo(resp_body_text: str) -> bool:
    """True when the service says trading is active (not manual, not paused)."""
    try:
        data = json.loads(resp_body_text)
    except Exception:
        return False
    if not isinstance(data, dict):
        return False
    mode = str(data.get("mode", "auto")).strip().lower()
    if mode == "manual":
        return False
    if bool(data.get("entries_paused", False)):
        return False
    return True


def _check_service_and_heal(service: str, prefix: Path) -> None:
    """Fallback poll when heartbeats arrive over HTTP instead of file relay."""
    try:
        with urllib.request.urlopen(service + "/api/state", timeout=3) as resp:
            state = json.loads(resp.read().decode("utf-8", "replace"))
        hb = (state or {}).get("heartbeat") or {}
        if hb.get("algo_trading") is not False:
            return
        with urllib.request.urlopen(service + "/api/config", timeout=3) as resp:
            cfg = (json.loads(resp.read().decode("utf-8", "replace")) or {}).get("config") or {}
        if str(cfg.get("execution_mode", "auto")).strip().lower() == "manual":
            return
        if bool(cfg.get("entries_paused", False)):
            return
        _maybe_heal_algo_trading(prefix)
    except Exception:
        pass


def process_one_req(req_path: Path, sandbox: Path, service: str, key: str,
                    last_processed: dict[str, tuple[int, int]],
                    prefix: Path | None = None) -> bool:
    try:
        st = req_path.stat()
        mtime = st.st_mtime_ns
        fname = req_path.name
        suffix = fname[len(RELAY_REQ.replace(".json", "")):-len(".json")]
        resp_name = f"xau_relay_resp{suffix}.json"
        resp_file = sandbox / resp_name

        raw = req_path.read_text(encoding="utf-8").strip()
        if not raw:
            return False
        request = json.loads(raw)
        rid = int(request.get("id", 0))

        last = last_processed.get(fname)
        if last is not None and (last[0] == mtime or last[1] == rid):
            return False

        req_path_str = request.get("path", "/")
        req_body = request.get("body")
        status, body = call(service, key, request.get("method", "POST"),
                            req_path_str,
                            req_body, request.get("body_b64"))
        flat = body.replace("\r", " ").replace("\n", " ")
        tmp = sandbox / (resp_name + ".tmp")
        tmp.write_text(f"{rid} {status}\n{flat}\n", encoding="utf-8")
        os.replace(tmp, resp_file)  # atomic: EA never reads a partial file
        last_processed[fname] = (mtime, rid)

        if (
            prefix is not None
            and req_path_str == "/heartbeat"
            and status == 200
            and isinstance(req_body, dict)
            and req_body.get("algo_trading") is False
            and _should_auto_enable_algo(body)
        ):
            _maybe_heal_algo_trading(prefix)
        return True
    except Exception:
        pass
    return False


def serve(prefix: Path, service: str, key: str, once: bool = False,
          explicit_files: Path | None = None) -> int:
    sandbox = explicit_files if explicit_files is not None else files_dir(prefix)
    if sandbox is None or not sandbox.is_dir():
        print(f"mt5_relay: no MQL5/Files sandbox found", file=sys.stderr)
        return 1
    print(f"mt5_relay: watching {sandbox} -> {service} (parallel per-symbol)", flush=True)
    last_processed: dict[str, tuple[int, int]] = {}
    in_flight: set[str] = set()
    state_lock = threading.Lock()
    last_relay_hb_ts = [0.0]
    last_fallback_ts = 0.0

    def _run_symbol(req_file: Path) -> None:
        fname = req_file.name
        try:
            # Snapshot per-symbol entry so worker doesn't mutate shared dict concurrently
            with state_lock:
                local_lp = {fname: last_processed[fname]} if fname in last_processed else {}
            handled = process_one_req(req_file, sandbox, service, key, local_lp, prefix=prefix)
            with state_lock:
                if fname in local_lp:
                    last_processed[fname] = local_lp[fname]
                if handled:
                    last_relay_hb_ts[0] = time.monotonic()
        finally:
            with state_lock:
                in_flight.discard(fname)

    if once:
        while True:
            try:
                for req_file in list(sandbox.glob("xau_relay_req*.json")):
                    if not req_file.name.endswith(".tmp"):
                        if process_one_req(req_file, sandbox, service, key, last_processed, prefix=prefix):
                            return 0
            except Exception:
                pass
            time.sleep(POLL_S)

    with ThreadPoolExecutor(max_workers=4, thread_name_prefix="relay") as pool:
        while True:
            try:
                for req_file in list(sandbox.glob("xau_relay_req*.json")):
                    fname = req_file.name
                    if fname.endswith(".tmp"):
                        continue
                    try:
                        mtime = req_file.stat().st_mtime_ns
                    except OSError:
                        continue
                    with state_lock:
                        if fname in in_flight:
                            continue
                        prev = last_processed.get(fname)
                        if prev is not None and prev[0] == mtime:
                            continue
                        in_flight.add(fname)
                    pool.submit(_run_symbol, req_file)
                now = time.monotonic()
                with state_lock:
                    hb_ts = last_relay_hb_ts[0]
                if (now - hb_ts) >= FALLBACK_POLL_S and (now - last_fallback_ts) >= FALLBACK_POLL_S:
                    last_fallback_ts = now
                    _check_service_and_heal(service, prefix)
            except Exception:
                pass                                    # never die: the EA must keep trading
            time.sleep(POLL_S)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--prefix", default=os.environ.get("WINEPREFIX", str(Path.home() / ".mt5")),
                    help="Wine prefix (Linux); ignored when --files-dir is given")
    ap.add_argument("--files-dir", default="",
                    help="explicit path to MQL5/Files (used on Windows, where the "
                         "terminal data folder is under AppData)")
    ap.add_argument("--service", default="http://127.0.0.1:9000")
    ap.add_argument("--env", default=str(Path(__file__).resolve().parents[1] / "service" / ".env"))
    ap.add_argument("--once", action="store_true", help="answer one request then exit")
    args = ap.parse_args()
    root = Path(__file__).resolve().parents[1]
    if not acquire_lock(root):
        print("mt5_relay: another relay is already running; exiting")
        return 0
    explicit = Path(args.files_dir) if args.files_dir else None
    return serve(Path(args.prefix).expanduser(), args.service.rstrip("/"),
                 feed_key(Path(args.env)), args.once, explicit)


if __name__ == "__main__":
    raise SystemExit(main())
