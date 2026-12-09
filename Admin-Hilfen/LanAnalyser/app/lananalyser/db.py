"""SQLite-Datenbank: Schema und kleine Hilfsfunktionen."""
from __future__ import annotations

import json
import sqlite3
import threading
from datetime import datetime, timezone
from pathlib import Path

DATA_DIR = Path(__file__).resolve().parent.parent / "data"
DB_PATH = DATA_DIR / "lananalyser.db"

SCHEMA = """
CREATE TABLE IF NOT EXISTS assets (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    name          TEXT,             -- automatisch ermittelter Name
    custom_name   TEXT,             -- vom Benutzer vergebener Name
    type          TEXT DEFAULT 'unknown',
    type_manual   INTEGER DEFAULT 0,
    vendor        TEXT,
    model         TEXT,
    serial        TEXT,
    firmware      TEXT,
    os            TEXT,
    workgroup     TEXT,
    notes         TEXT,
    is_self       INTEGER DEFAULT 0,
    online        INTEGER DEFAULT 0,
    first_seen    TEXT,
    last_seen     TEXT
);
CREATE TABLE IF NOT EXISTS interfaces (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    asset_id   INTEGER NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    mac        TEXT UNIQUE,
    ip         TEXT,
    vendor     TEXT,
    conn_type  TEXT,               -- LAN / WLAN laut Fritzbox
    last_seen  TEXT
);
CREATE TABLE IF NOT EXISTS links (
    child_id   INTEGER PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
    parent_id  INTEGER REFERENCES assets(id) ON DELETE SET NULL,
    port       TEXT,
    source     TEXT                -- fritzbox-mesh, gateway, manual
);
CREATE TABLE IF NOT EXISTS placement (
    asset_id   INTEGER PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
    floor      INTEGER NOT NULL,
    x          REAL NOT NULL,
    y          REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS snapshots (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    asset_id   INTEGER NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    collector  TEXT NOT NULL,
    ts         TEXT NOT NULL,
    data       TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_snap_asset ON snapshots(asset_id, collector, ts);
CREATE TABLE IF NOT EXISTS scans (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    started    TEXT,
    finished   TEXT,
    status     TEXT,
    summary    TEXT,
    log        TEXT
);
CREATE TABLE IF NOT EXISTS events (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    ts         TEXT NOT NULL,
    asset_id   INTEGER REFERENCES assets(id) ON DELETE CASCADE,
    kind       TEXT NOT NULL,      -- new, offline, online, ip, software, updates, disk, security, scan_error
    text       TEXT NOT NULL,
    data       TEXT,
    seen       INTEGER DEFAULT 0
);
CREATE INDEX IF NOT EXISTS ix_events_ts ON events(ts);
CREATE TABLE IF NOT EXISTS traffic (
    dev_key   TEXT NOT NULL,       -- asset_id als Text, sonst "name:<Name>"
    day       TEXT NOT NULL,       -- YYYY-MM-DD (lokale Zeit)
    down      INTEGER DEFAULT 0,   -- Bytes empfangen (aufsummiert aus den Abtastungen)
    up        INTEGER DEFAULT 0,   -- Bytes gesendet
    PRIMARY KEY (dev_key, day)
);
CREATE TABLE IF NOT EXISTS presence (
    asset_id   INTEGER NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
    scan_id    INTEGER,            -- in diesem Scan gesehen
    ts         TEXT NOT NULL,
    PRIMARY KEY (asset_id, scan_id)
);
CREATE INDEX IF NOT EXISTS ix_presence_ts ON presence(ts);
CREATE TABLE IF NOT EXISTS settings (
    key   TEXT PRIMARY KEY,
    value TEXT
);
"""

_lock = threading.RLock()


def now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def connect() -> sqlite3.Connection:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(DB_PATH, check_same_thread=False, timeout=30)
    con.row_factory = sqlite3.Row
    con.execute("PRAGMA busy_timeout = 15000")   # kurz warten, falls eine zweite Instanz noch schreibt
    con.execute("PRAGMA foreign_keys = ON")
    con.execute("PRAGMA journal_mode = WAL")
    return con


_con: sqlite3.Connection | None = None

# Spalten, die nach der ersten Version dazugekommen sind
MIGRATIONS = [
    ("assets", "notify", "INTEGER DEFAULT 1"),            # 0 = keine Meldungen für dieses Gerät
    ("assets", "offline_notified", "INTEGER DEFAULT 0"),  # Offline-Meldung wurde schon erzeugt
    ("scans", "trigger", "TEXT"),                         # manuell / Zeitplan
]


def _migrate(con: sqlite3.Connection) -> None:
    for table, col, decl in MIGRATIONS:
        cols = {r[1] for r in con.execute(f"PRAGMA table_info({table})")}
        if col not in cols:
            con.execute(f"ALTER TABLE {table} ADD COLUMN {col} {decl}")


def get() -> sqlite3.Connection:
    global _con
    with _lock:
        if _con is None:
            _con = connect()
            _con.executescript(SCHEMA)
            _migrate(_con)
            _con.commit()
        return _con


def q(sql: str, args: tuple | list = ()) -> list[dict]:
    with _lock:
        return [dict(r) for r in get().execute(sql, args).fetchall()]


def q1(sql: str, args: tuple | list = ()) -> dict | None:
    rows = q(sql, args)
    return rows[0] if rows else None


def ex(sql: str, args: tuple | list = ()) -> int:
    with _lock:
        cur = get().execute(sql, args)
        get().commit()
        return cur.lastrowid


# ---------------------------------------------------------------- settings
def get_setting(key: str, default=None):
    row = q1("SELECT value FROM settings WHERE key=?", (key,))
    if row is None:
        return default
    return json.loads(row["value"])


def set_setting(key: str, value) -> None:
    ex("INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
       (key, json.dumps(value)))


PRESENCE_KEEP_DAYS = 90


def prune_presence() -> None:
    from datetime import timedelta
    old = (datetime.now(timezone.utc) - timedelta(days=PRESENCE_KEEP_DAYS)).replace(microsecond=0).isoformat()
    ex("DELETE FROM presence WHERE ts < ?", (old,))
