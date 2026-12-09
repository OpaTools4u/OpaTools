"""Start: python -m lananalyser [--host 127.0.0.1] [--port 8470] [--no-browser]"""
from __future__ import annotations

import argparse
import os
import sys
import threading
import webbrowser
from pathlib import Path

DATA = Path(__file__).resolve().parent.parent / "data"


def _no_console() -> None:
    """Unter pythonw.exe (Start ohne Konsolenfenster) gibt es kein stdout/stderr: Ausgaben in eine Logdatei."""
    if sys.stdout is None or sys.stderr is None:
        DATA.mkdir(parents=True, exist_ok=True)
        log = DATA / "lananalyser.log"
        if log.exists() and log.stat().st_size > 2_000_000:
            log.replace(DATA / "lananalyser.old.log")
        f = open(log, "a", encoding="utf-8", buffering=1)
        sys.stdout = sys.stdout or f
        sys.stderr = sys.stderr or f


def main() -> None:
    _no_console()
    import uvicorn

    ap = argparse.ArgumentParser(prog="lananalyser")
    ap.add_argument("--host", default="127.0.0.1",
                    help="127.0.0.1 = nur dieser Rechner (Standard); 0.0.0.0 = aus dem ganzen Netz erreichbar")
    ap.add_argument("--port", type=int, default=8470)
    ap.add_argument("--no-browser", action="store_true")
    args = ap.parse_args()
    url = f"http://{'localhost' if args.host in ('127.0.0.1', '0.0.0.0') else args.host}:{args.port}/"
    print(f"\n  LanAnalyser läuft auf {url}  (Beenden mit Strg+C oder dem Knopf „Ende“)\n", flush=True)
    DATA.mkdir(parents=True, exist_ok=True)
    pid_file = DATA / "lananalyser.pid"
    if not args.no_browser:
        threading.Timer(1.5, lambda: webbrowser.open(url)).start()
    code = 0
    server = uvicorn.Server(uvicorn.Config("lananalyser.main:app", host=args.host, port=args.port,
                                           log_level="warning", use_colors=False))

    def write_pid():  # erst wenn der Port wirklich gebunden ist
        for _ in range(600):
            if server.started:
                pid_file.write_text(str(os.getpid()))
                return
            threading.Event().wait(0.1)

    threading.Thread(target=write_pid, daemon=True).start()
    try:
        server.run()
        if not server.started:
            code = 3
    except SystemExit as e:  # z. B. Start fehlgeschlagen (Port belegt, Datenbank gesperrt)
        code = e.code if isinstance(e.code, int) else 1
    except BaseException:
        import traceback
        traceback.print_exc()
        code = 1
    finally:
        _cleanup(pid_file, code)


def _cleanup(pid_file: Path, code: int) -> None:
    """Beim Beenden – auch nach einem Fehler – nichts zurücklassen: PID-Datei weg, Unterprozesse
    (Ping, PowerShell-Inventar) und der eigene Prozess werden beendet."""
    if code:
        print(f"LanAnalyser beendet mit Fehlercode {code}", flush=True)
    try:
        if pid_file.read_text().strip() == str(os.getpid()):
            pid_file.unlink()
    except OSError:
        pass
    try:
        sys.stdout.flush()
    except Exception:
        pass
    if sys.platform.startswith("win"):
        import subprocess
        subprocess.run(["taskkill", "/F", "/T", "/PID", str(os.getpid())], stdin=subprocess.DEVNULL,
                       capture_output=True, creationflags=0x08000000)
    os._exit(code)


if __name__ == "__main__":
    main()
