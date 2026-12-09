"""Verschlüsselte Ablage von Zugangsdaten.

Der Schlüssel liegt in data/secret.key (bzw. in der Umgebungsvariable
LANANALYSER_KEY) und nie in der Datenbank. Wer nur die Datenbank kopiert,
kann die Passwörter nicht lesen.
"""
from __future__ import annotations

import os

from cryptography.fernet import Fernet, InvalidToken

from . import db

KEY_FILE = db.DATA_DIR / "secret.key"


def _fernet() -> Fernet:
    key = os.environ.get("LANANALYSER_KEY")
    if not key:
        db.DATA_DIR.mkdir(parents=True, exist_ok=True)
        if not KEY_FILE.exists():
            KEY_FILE.write_bytes(Fernet.generate_key())
        key = KEY_FILE.read_bytes().decode().strip()
    return Fernet(key.encode() if isinstance(key, str) else key)


def set_secret(name: str, value: str | None) -> None:
    if not value:
        db.ex("DELETE FROM settings WHERE key=?", (f"secret:{name}",))
        return
    db.set_setting(f"secret:{name}", _fernet().encrypt(value.encode()).decode())


def get_secret(name: str) -> str | None:
    token = db.get_setting(f"secret:{name}")
    if not token:
        return None
    try:
        return _fernet().decrypt(token.encode()).decode()
    except InvalidToken:
        return None


def has_secret(name: str) -> bool:
    return db.get_setting(f"secret:{name}") is not None
