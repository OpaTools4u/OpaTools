"""Lizenz- und Geräteprüfung.

LanAnalyser läuft nur auf Geräten, die der Betreiber freigeschaltet hat – entweder weil die
Geräte-ID in der Liste APPROVED steht oder weil ein passender Lizenzschlüssel eingegeben wurde.

Die Geräte-ID ist ein stabiler Fingerabdruck des Rechners (Windows-MachineGuid bzw. /etc/machine-id,
sonst Rechnername + MAC). Der Schlüssel wird aus Geräte-ID und dem geheimen SECRET berechnet.

Hinweis: Das ist ein Schutz gegen einfaches Weitergeben, kein echter Kopierschutz – der Quellcode
liegt offen. Der Generator (werkzeuge/lizenz_generator.html) verwendet dieselbe Formel.
"""
from __future__ import annotations

import platform
import subprocess
import sys
import uuid

from . import db

# --------------------------------------------------------------------------
# 1) Dein geheimes Kennwort. Muss mit dem Kennwort im Generator übereinstimmen.
#    Bitte einmal auf einen eigenen Wert ändern.
SECRET = "HIER-EIGENES-KENNWORT-EINTRAGEN"  # im Repo bewusst nicht der echte Wert

# 2) Dauerhaft freigeschaltete Geräte-IDs (je eine Zeile), z. B.:
#       "LA-ABCD-1234-EF56-78",   # Max Mustermann
#    Alternativ nichts eintragen und stattdessen Lizenzschlüssel herausgeben.
APPROVED: list[str] = [
    # "LA-XXXX-XXXX-XXXX-XX",   # <-- hier eine freigeschaltete Geräte-ID eintragen
]
# --------------------------------------------------------------------------

KEY_PREFIX = "LAN1-"


def _fnv(s: str) -> str:
    """FNV-1a-Hash (32 Bit) als Base36, 7 Zeichen. Identisch mit dem Generator (JavaScript)."""
    h = 0x811C9DC5
    for ch in s:
        h ^= ord(ch) & 0xFF
        h = (h + ((h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24))) & 0xFFFFFFFF
    digits = "0123456789abcdefghijklmnopqrstuvwxyz"
    out = ""
    n = h
    if n == 0:
        out = "0"
    while n:
        out = digits[n % 36] + out
        n //= 36
    return out.upper().rjust(7, "0")


def _raw_machine() -> str:
    """Möglichst stabile, gerätegebundene Merkmale sammeln."""
    parts: list[str] = []
    if sys.platform.startswith("win"):
        try:
            import winreg

            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Cryptography") as k:
                parts.append(winreg.QueryValueEx(k, "MachineGuid")[0])
        except OSError:
            pass
    else:
        for path in ("/etc/machine-id", "/var/lib/dbus/machine-id"):
            try:
                parts.append(open(path, encoding="ascii").read().strip())
                break
            except OSError:
                continue
    if not parts:
        # Rückfall: Rechnername und MAC-Adresse
        parts.append(platform.node() or "?")
        parts.append(f"{uuid.getnode():012x}")
    return "|".join(p for p in parts if p)


_cached_id: str | None = None


def machine_id() -> str:
    """Geräte-ID im Format LA-XXXX-XXXX-XXXX-XX (14 Zeichen aus dem Fingerabdruck)."""
    global _cached_id
    if _cached_id:
        return _cached_id
    raw = _raw_machine()
    h = _fnv(raw) + _fnv(raw[::-1])  # 14 Zeichen
    _cached_id = "LA-" + "-".join(h[i:i + 4] for i in range(0, len(h), 4))
    return _cached_id


def key_for(mid: str) -> str:
    """Gültiger Lizenzschlüssel für eine Geräte-ID (gleiche Formel wie der Generator)."""
    return KEY_PREFIX + _fnv(mid.strip().upper() + "|" + SECRET)


def is_licensed() -> bool:
    mid = machine_id()
    if mid.upper() in (d.strip().upper() for d in APPROVED):
        return True
    saved = db.get_setting("license_key", "")
    return bool(saved) and saved.strip() == key_for(mid)


def activate(key: str) -> bool:
    """Schlüssel prüfen und bei Erfolg speichern."""
    if (key or "").strip() == key_for(machine_id()):
        db.set_setting("license_key", key.strip())
        return True
    return False


def status() -> dict:
    return {"licensed": is_licensed(), "machine_id": machine_id()}
