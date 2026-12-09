"""Hersteller anhand der MAC-Adresse (IEEE-Liste, wird beim ersten Scan einmalig heruntergeladen)."""
from __future__ import annotations

import csv
import io
import time
import urllib.request

from .. import db
from .local import is_random_mac

URL = "https://standards-oui.ieee.org/oui/oui.csv"
FILE = db.DATA_DIR / "oui.csv"
_cache: dict[str, str] | None = None


def ensure_list(log=print) -> None:
    """Lädt die Liste, wenn sie fehlt oder älter als 90 Tage ist."""
    if FILE.exists() and time.time() - FILE.stat().st_mtime < 90 * 86400:
        return
    try:
        log("Lade Herstellerliste (IEEE OUI) …")
        req = urllib.request.Request(URL, headers={"User-Agent": "LanAnalyser/0.1"})
        with urllib.request.urlopen(req, timeout=30) as r:
            data = r.read()
        db.DATA_DIR.mkdir(parents=True, exist_ok=True)
        FILE.write_bytes(data)
        global _cache
        _cache = None
    except Exception as e:  # ohne Liste geht es trotzdem weiter
        log(f"Herstellerliste nicht geladen: {e}")


def _load() -> dict[str, str]:
    global _cache
    if _cache is None:
        _cache = {}
        if FILE.exists():
            text = FILE.read_text(encoding="utf-8", errors="replace")
            for row in csv.reader(io.StringIO(text)):
                if len(row) >= 3 and len(row[1]) == 6:
                    _cache[row[1].upper()] = row[2].strip()
    return _cache


def vendor(mac: str | None) -> str | None:
    if not mac:
        return None
    if is_random_mac(mac):
        return "Zufällige MAC (Privatsphäre-Modus)"
    return _load().get(mac.replace(":", "")[:6])
