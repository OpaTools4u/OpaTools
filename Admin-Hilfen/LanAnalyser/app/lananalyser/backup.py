"""Sicherung, Leeren und Wiederherstellen der Daten.

Eine Sicherung ist eine ZIP-Datei im Backup-Ordner (Standard: <LanAnalyser>/backups) mit
  lananalyser.db   – vollständige Datenbank (Geräte, Verlauf, Einstellungen, Grundriss)
  secret.key       – Schlüssel für die verschlüsselt gespeicherten Passwörter
  fritz_mesh.json  – letzte Mesh-Topologie der Fritzbox (falls vorhanden)
  meta.json        – Zeitpunkt, Version, Anzahl Geräte usw.
Paketmitschnitte (data/captures) sind nicht enthalten, sie können sehr groß werden.

Lizenzschlüssel und Backup-Ordner dieses Rechners bleiben bei einer Wiederherstellung erhalten,
damit eine Sicherung von einem anderen Rechner den eigenen Zugang nicht sperrt.
"""
from __future__ import annotations

import json
import re
import shutil
import sqlite3
import tempfile
import zipfile
from datetime import datetime
from pathlib import Path

from . import __version__, db

# neben dem Programmordner; im Docker-Container (/app) im Datenordner, damit es im Volume landet
_root = db.DATA_DIR.parent.parent
DEFAULT_DIR = db.DATA_DIR / "backups" if _root == Path(_root.anchor) else _root / "backups"
PREFIX = "LanAnalyser-Backup_"
KEEP_LOCAL = ("license_key", "backup_dir")   # gehören zum Rechner, nicht zu den Daten

# Tabellen mit Inventar- und Verlaufsdaten (Reihenfolge wegen Fremdschlüsseln: Kinder zuerst)
INVENTORY_TABLES = ("presence", "placement", "links", "snapshots", "events", "interfaces", "traffic", "scans", "assets")


def backup_dir() -> Path:
    d = (db.get_setting("backup_dir", "") or "").strip()
    p = Path(d).expanduser() if d else DEFAULT_DIR
    return p


def _safe_name(name: str) -> Path:
    # nur Dateien direkt im Backup-Ordner, keine Pfade
    if not re.fullmatch(r"[\w.\-]+\.zip", name or "") or not name.startswith(PREFIX):
        raise ValueError("Ungültiger Name einer Sicherung.")
    p = backup_dir() / name
    if not p.is_file():
        raise FileNotFoundError("Diese Sicherung gibt es nicht (mehr).")
    return p


def _counts(con: sqlite3.Connection) -> dict:
    out = {}
    for t, key in (("assets", "devices"), ("scans", "scans"), ("events", "events"), ("snapshots", "details")):
        try:
            out[key] = con.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0]
        except sqlite3.Error:
            out[key] = None
    return out


def create(label: str = "", kind: str = "manuell") -> dict:
    """Aktuellen Stand sichern. kind: manuell / vor-leeren / vor-wiederherstellen."""
    target = backup_dir()
    target.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now().strftime("%Y-%m-%d_%H%M%S")
    slug = re.sub(r"[^\w\-]+", "-", label.strip())[:40].strip("-")
    name = f"{PREFIX}{stamp}" + (f"_{slug}" if slug else "") + ".zip"
    path = target / name
    n = 1
    while path.exists():
        n += 1
        path = target / name.replace(".zip", f"-{n}.zip")
    with tempfile.TemporaryDirectory() as tmp:
        dbcopy = Path(tmp) / "lananalyser.db"
        dst = sqlite3.connect(dbcopy)
        with db._lock:
            db.get().commit()
            db.get().backup(dst)          # konsistente Kopie, auch während LanAnalyser läuft
        counts = _counts(dst)
        dst.close()
        meta = {"app": "LanAnalyser", "version": __version__, "created": db.now(), "label": label.strip(),
                "kind": kind, "counts": counts}
        with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
            z.write(dbcopy, "lananalyser.db")
            for extra in ("secret.key", "fritz_mesh.json"):
                f = db.DATA_DIR / extra
                if f.is_file():
                    z.write(f, extra)
            z.writestr("meta.json", json.dumps(meta, indent=1, ensure_ascii=False))
    return _info(path)


def _info(path: Path) -> dict:
    meta = {}
    try:
        with zipfile.ZipFile(path) as z:
            meta = json.loads(z.read("meta.json").decode("utf-8"))
    except Exception:
        pass
    st = path.stat()
    return {"name": path.name, "size": st.st_size,
            "created": meta.get("created") or datetime.fromtimestamp(st.st_mtime).astimezone().isoformat(),
            "label": meta.get("label", ""), "kind": meta.get("kind", ""), "version": meta.get("version"),
            "counts": meta.get("counts", {}), "valid": bool(meta)}


def list_all() -> dict:
    d = backup_dir()
    items = []
    if d.is_dir():
        items = [_info(p) for p in d.glob(f"{PREFIX}*.zip") if p.is_file()]
    items.sort(key=lambda i: i["created"], reverse=True)
    with db._lock:
        current = _counts(db.get())
    return {"dir": str(d.resolve() if d.exists() else d), "default_dir": str(DEFAULT_DIR),
            "custom": bool((db.get_setting("backup_dir", "") or "").strip()), "items": items, "current": current}


def delete(name: str) -> None:
    _safe_name(name).unlink()


def path_of(name: str) -> Path:
    return _safe_name(name)


def _reset_runtime() -> None:
    """Zwischenstände im Speicher verwerfen, die auf alte Geräte-IDs zeigen."""
    from . import internet, scanner
    internet.STATE["devices"] = {}
    scanner.INV_STATE.clear()


def clear() -> dict:
    """Geräte, Details, Verlauf, Meldungen und Verbrauch löschen. Einstellungen, Zugangsdaten,
    Lizenz, Etagen, Grundriss und Zeitplan bleiben."""
    with db._lock:
        con = db.get()
        con.execute("PRAGMA foreign_keys = OFF")
        try:
            for t in INVENTORY_TABLES:
                con.execute(f"DELETE FROM {t}")
            con.execute("DELETE FROM settings WHERE key='gateway_asset_id' OR key LIKE 'mesh_node:%'")
            try:
                con.execute("DELETE FROM sqlite_sequence WHERE name IN (%s)" % ",".join("?" * len(INVENTORY_TABLES)),
                            INVENTORY_TABLES)
            except sqlite3.OperationalError:
                pass
            con.commit()
        finally:
            con.execute("PRAGMA foreign_keys = ON")
        try:
            con.execute("VACUUM")
        except sqlite3.Error:
            pass
    (db.DATA_DIR / "fritz_mesh.json").unlink(missing_ok=True)
    _reset_runtime()
    return {"ok": True}


def restore(name: str) -> dict:
    src_zip = _safe_name(name)
    with zipfile.ZipFile(src_zip) as z:
        names = set(z.namelist())
        if "lananalyser.db" not in names:
            raise ValueError("Die Sicherung enthält keine Datenbank.")
        with tempfile.TemporaryDirectory() as tmp:
            z.extract("lananalyser.db", tmp)
            src = sqlite3.connect(Path(tmp) / "lananalyser.db")
            ok = src.execute("PRAGMA integrity_check").fetchone()[0]
            if ok != "ok":
                src.close()
                raise ValueError(f"Die Datenbank in der Sicherung ist beschädigt ({ok}).")
            # vorher den aktuellen Stand automatisch sichern
            safety = create("vor-Wiederherstellung", kind="vor-wiederherstellen")
            with db._lock:
                con = db.get()
                keep = {k: db.get_setting(k) for k in KEEP_LOCAL}
                con.commit()
                src.backup(con)
                src.close()
                con.executescript(db.SCHEMA)
                db._migrate(con)
                con.commit()
                for k, v in keep.items():
                    if v is None:
                        db.ex("DELETE FROM settings WHERE key=?", (k,))
                    else:
                        db.set_setting(k, v)
        if "secret.key" in names:
            key = z.read("secret.key")
            kf = db.DATA_DIR / "secret.key"
            if not kf.is_file() or kf.read_bytes().strip() != key.strip():
                if kf.is_file():
                    shutil.copy2(kf, db.DATA_DIR / "secret.key.alt")
                kf.write_bytes(key)
        mesh = db.DATA_DIR / "fritz_mesh.json"
        if "fritz_mesh.json" in names:
            mesh.write_bytes(z.read("fritz_mesh.json"))
        else:
            mesh.unlink(missing_ok=True)
    _reset_runtime()
    return {"ok": True, "safety": safety}
