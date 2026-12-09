"""Meldungen: neue und verschwundene Geräte, Software-Änderungen, fehlende Updates usw."""
from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone

from . import db

KINDS = {
    "new": "Neues Gerät",
    "offline": "Nicht mehr erreichbar",
    "online": "Wieder da",
    "ip": "IP-Adresse geändert",
    "software": "Software geändert",
    "updates": "Fehlende Updates",
    "disk": "Speicherplatz knapp",
    "security": "Sicherheit",
    "scan_error": "Scan-Fehler",
}

DEFAULTS = {
    "events_enabled": list(KINDS),   # welche Arten gemeldet werden
    "offline_after_min": 60,          # erst melden, wenn ein Gerät so lange nicht gesehen wurde
    "disk_free_percent": 10,          # Warnschwelle für Laufwerke
    "events_keep_days": 90,
}


def cfg(key: str):
    return db.get_setting(key, DEFAULTS[key])


def add(kind: str, text: str, asset_id: int | None = None, data: dict | None = None) -> None:
    if kind not in (cfg("events_enabled") or []):
        return
    if asset_id is not None:
        row = db.q1("SELECT notify FROM assets WHERE id=?", (asset_id,))
        if row and row.get("notify") == 0:
            return
    db.ex("INSERT INTO events(ts,asset_id,kind,text,data) VALUES(?,?,?,?,?)",
          (db.now(), asset_id, kind, text, json.dumps(data, ensure_ascii=False, default=str) if data else None))


def name(aid: int) -> str:
    r = db.q1("SELECT COALESCE(a.custom_name, a.name, i.ip, 'Gerät ' || a.id) n FROM assets a"
              " LEFT JOIN interfaces i ON i.asset_id=a.id WHERE a.id=?", (aid,))
    return (r or {}).get("n") or f"Gerät {aid}"


def check_offline() -> None:
    """Nach einem Scan: Geräte melden, die länger als die Schwelle nicht gesehen wurden."""
    limit = (datetime.now(timezone.utc) - timedelta(minutes=int(cfg("offline_after_min") or 0))).replace(microsecond=0).isoformat()
    for a in db.q("SELECT id, last_seen FROM assets WHERE online=0 AND offline_notified=0 AND last_seen < ?", (limit,)):
        add("offline", f"{name(a['id'])} ist seit {_fmt(a['last_seen'])} nicht mehr im Netz.", a["id"])
        db.ex("UPDATE assets SET offline_notified=1 WHERE id=?", (a["id"],))
    days = int(cfg("events_keep_days") or 90)
    old = (datetime.now(timezone.utc) - timedelta(days=days)).isoformat()
    db.ex("DELETE FROM events WHERE ts < ?", (old,))


def _fmt(ts: str | None) -> str:
    if not ts:
        return "?"
    try:
        return datetime.fromisoformat(ts).astimezone().strftime("%d.%m. %H:%M")
    except ValueError:
        return ts


def windows_inventory(aid: int, prev: dict | None, inv: dict) -> None:
    """Meldungen aus dem Vergleich zweier Windows-Inventare."""
    n = name(aid)
    ch = inv.get("changes") or {}
    if prev is not None and (ch.get("added") or ch.get("removed") or ch.get("updated")):
        parts = []
        if ch.get("added"):
            parts.append(f"{len(ch['added'])} neu")
        if ch.get("updated"):
            parts.append(f"{len(ch['updated'])} aktualisiert")
        if ch.get("removed"):
            parts.append(f"{len(ch['removed'])} entfernt")
        add("software", f"{n}: Software {', '.join(parts)}.", aid,
            {k: ch.get(k) for k in ("added", "updated", "removed")})
    missing = inv.get("missing_updates")
    if missing:
        old = {u.get("title") for u in (prev or {}).get("missing_updates") or []}
        fresh = [u for u in missing if u.get("title") not in old]
        if fresh:
            add("updates", f"{n}: {len(missing)} Update(s) fehlen, davon {len(fresh)} neu.", aid,
                {"titles": [u.get("title") for u in fresh][:30]})
    limit = float(cfg("disk_free_percent") or 0)
    prev_low = {v.get("drive") for v in (prev or {}).get("volumes") or [] if _low(v, limit)}
    for v in inv.get("volumes") or []:
        if _low(v, limit) and v.get("drive") not in prev_low:
            add("disk", f"{n}: Laufwerk {v.get('drive')} hat nur noch {v.get('free_gb')} GB frei "
                        f"({round(100 * v['free_gb'] / v['size_gb'])} %).", aid)
    d_old, d_new = (prev or {}).get("defender") or {}, inv.get("defender") or {}
    if d_new.get("realtime") is False and d_old.get("realtime") is not False:
        add("security", f"{n}: Echtzeitschutz von Microsoft Defender ist aus.", aid)
    fw_old = {f.get("profile") for f in (prev or {}).get("firewall") or [] if f.get("enabled") is False}
    for f in inv.get("firewall") or []:
        if f.get("enabled") is False and f.get("profile") not in fw_old and prev is not None:
            add("security", f"{n}: Firewall-Profil „{f.get('profile')}“ wurde ausgeschaltet.", aid)


def _low(v: dict, limit: float) -> bool:
    try:
        return limit > 0 and v["size_gb"] > 1 and 100 * v["free_gb"] / v["size_gb"] < limit
    except (KeyError, TypeError, ZeroDivisionError):
        return False
