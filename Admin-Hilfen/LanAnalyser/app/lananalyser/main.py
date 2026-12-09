"""Web-API und Auslieferung der Oberfläche."""
from __future__ import annotations

import ipaddress
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

from . import __version__, backup, capture, classify, db, events, fritzcaps, internet, license as lic, scanner, schedule, secretstore

WEB = Path(__file__).resolve().parent.parent / "web"
app = FastAPI(title="LanAnalyser", version=__version__)


@app.on_event("startup")
def _startup():
    db.get()
    schedule.start_thread()
    internet.start_thread()
    # Einmalig feststellen, welche FRITZ!OS-Version da ist und was sie kann (später bei jedem Scan aktualisiert)
    if db.get_setting("fritz_enabled", True) and not fritzcaps.get().get("checked"):
        _fritz_check_background()


@app.middleware("http")
async def no_cache(request, call_next):
    # Ohne gültige Lizenz sind alle Daten-Endpunkte gesperrt; nur die Lizenzprüfung bleibt offen.
    p = request.url.path
    if p.startswith("/api/") and p != "/api/license" and not lic.is_licensed():
        from fastapi.responses import JSONResponse
        return JSONResponse({"detail": "Dieses Gerät ist nicht lizenziert.", "unlicensed": True}, status_code=403)
    resp = await call_next(request)
    if p == "/" or p.startswith("/static/"):
        resp.headers["Cache-Control"] = "no-cache"
    return resp


class LicenseIn(BaseModel):
    key: str = ""


@app.get("/api/license")
def license_status():
    return lic.status()


@app.post("/api/license")
def license_activate(body: LicenseIn):
    if lic.activate(body.key):
        return {"licensed": True}
    raise HTTPException(400, "Dieser Schlüssel passt nicht zu diesem Gerät.")


# ------------------------------------------------------------------ Hilfen
def _assets() -> list[dict]:
    rows = db.q("""
        SELECT a.*, l.parent_id, l.port AS parent_port, l.source AS link_source,
               p.floor, p.x, p.y
        FROM assets a
        LEFT JOIN links l ON l.child_id = a.id
        LEFT JOIN placement p ON p.asset_id = a.id
        ORDER BY a.id""")
    itfs: dict[int, list] = {}
    for i in db.q("SELECT * FROM interfaces ORDER BY id"):
        itfs.setdefault(i["asset_id"], []).append(i)
    for r in rows:
        r["interfaces"] = itfs.get(r["id"], [])
        first = r["interfaces"][0] if r["interfaces"] else {}
        r["ip"] = first.get("ip")
        r["mac"] = first.get("mac")
        r["conn_type"] = first.get("conn_type")
        r["display_name"] = r["custom_name"] or r["name"] or r["ip"] or f"Gerät {r['id']}"
        r["type_label"] = classify.TYPES.get(r["type"], r["type"])
    return rows


def _ip_key(r):
    try:
        return (0, int(ipaddress.ip_address(r["ip"])))
    except Exception:
        return (1, 0)


# ------------------------------------------------------------------ Geräte
IN_DOCKER = Path("/.dockerenv").exists()


@app.get("/api/meta")
def meta():
    return {"version": __version__, "types": classify.TYPES, "docker": IN_DOCKER}


@app.post("/api/shutdown")
def shutdown():
    """Knopf „Ende“: beendet LanAnalyser vollständig – laufende Scans, Zeitplan, Webserver und alle
    Unterprozesse (Ping, PowerShell). Im Docker-Container endet damit der Container."""
    def stop():
        time.sleep(0.6)  # Antwort noch ausliefern
        try:
            (db.DATA_DIR / "lananalyser.pid").unlink(missing_ok=True)
        except OSError:
            pass
        if sys.platform.startswith("win"):
            # ganzen Prozessbaum beenden, auch eine gerade laufende PowerShell-Abfrage
            subprocess.run(["taskkill", "/F", "/T", "/PID", str(os.getpid())], stdin=subprocess.DEVNULL,
                           capture_output=True, creationflags=0x08000000)
        os._exit(0)

    threading.Thread(target=stop, daemon=True).start()
    return {"ok": True, "docker": IN_DOCKER}


@app.get("/api/assets")
def list_assets():
    return sorted(_assets(), key=_ip_key)


@app.get("/api/assets/{aid}")
def get_asset(aid: int):
    a = next((r for r in _assets() if r["id"] == aid), None)
    if not a:
        raise HTTPException(404, "Gerät nicht gefunden")
    snaps = {}
    for s in db.q("SELECT collector, ts, data FROM snapshots WHERE asset_id=? ORDER BY id DESC", (aid,)):
        snaps.setdefault(s["collector"], {"ts": s["ts"], "data": json.loads(s["data"])})
    a["snapshots"] = snaps
    a["children"] = [r["child_id"] for r in db.q("SELECT child_id FROM links WHERE parent_id=?", (aid,))]
    return a


class AssetPatch(BaseModel):
    custom_name: str | None = None
    type: str | None = None
    notes: str | None = None
    notify: bool | None = None
    parent_id: int | None = None
    parent_port: str | None = None
    reset_parent: bool = False


@app.patch("/api/assets/{aid}")
def patch_asset(aid: int, p: AssetPatch):
    if not db.q1("SELECT id FROM assets WHERE id=?", (aid,)):
        raise HTTPException(404)
    fields = p.model_fields_set
    if "custom_name" in fields:
        db.ex("UPDATE assets SET custom_name=? WHERE id=?", ((p.custom_name or "").strip() or None, aid))
    if "notes" in fields:
        db.ex("UPDATE assets SET notes=? WHERE id=?", (p.notes, aid))
    if "notify" in fields and p.notify is not None:
        db.ex("UPDATE assets SET notify=? WHERE id=?", (1 if p.notify else 0, aid))
    if "type" in fields and p.type:
        if p.type not in classify.TYPES:
            raise HTTPException(400, "Unbekannter Typ")
        db.ex("UPDATE assets SET type=?, type_manual=1 WHERE id=?", (p.type, aid))
    if p.reset_parent:
        db.ex("DELETE FROM links WHERE child_id=? AND source='manual'", (aid,))
    elif "parent_id" in fields and p.parent_id:
        if p.parent_id == aid or _is_descendant(p.parent_id, aid):
            raise HTTPException(400, "Ein Gerät kann nicht unter sich selbst hängen")
        db.ex("INSERT INTO links(child_id,parent_id,port,source) VALUES(?,?,?, 'manual') "
              "ON CONFLICT(child_id) DO UPDATE SET parent_id=excluded.parent_id, port=excluded.port, source='manual'",
              (aid, p.parent_id, p.parent_port or ""))
    return get_asset(aid)


def _is_descendant(candidate: int, ancestor: int) -> bool:
    cur, seen = candidate, set()
    while cur and cur not in seen:
        seen.add(cur)
        row = db.q1("SELECT parent_id FROM links WHERE child_id=?", (cur,))
        cur = row["parent_id"] if row else None
        if cur == ancestor:
            return True
    return False


@app.delete("/api/assets/{aid}")
def delete_asset(aid: int):
    db.ex("DELETE FROM assets WHERE id=?", (aid,))
    return {"ok": True}


# ------------------------------------------------------------------ Windows-Inventar
@app.post("/api/assets/{aid}/windows")
def windows_inventory(aid: int):
    try:
        if not scanner.start_inventory(aid):
            raise HTTPException(409, "Läuft bereits")
    except ValueError as e:
        raise HTTPException(400, str(e))
    return {"ok": True}


@app.get("/api/assets/{aid}/windows")
def windows_status(aid: int):
    return scanner.INV_STATE.get(aid, {"running": False})


@app.get("/api/assets/{aid}/bitlocker")
def bitlocker_keys(aid: int):
    """Wiederherstellungsschlüssel entschlüsselt anzeigen (nur auf Anforderung in der Oberfläche)."""
    raw = secretstore.get_secret(f"bitlocker:{aid}")
    return json.loads(raw) if raw else {}


# ------------------------------------------------------------------ Grundriss
class Place(BaseModel):
    floor: int
    x: float
    y: float


@app.put("/api/placement/{aid}")
def place(aid: int, p: Place):
    db.ex("INSERT INTO placement(asset_id,floor,x,y) VALUES(?,?,?,?) "
          "ON CONFLICT(asset_id) DO UPDATE SET floor=excluded.floor, x=excluded.x, y=excluded.y",
          (aid, p.floor, p.x, p.y))
    return {"ok": True}


class PlaceMany(BaseModel):
    id: int
    floor: int
    x: float
    y: float


@app.put("/api/placement")
def place_many(items: list[PlaceMany]):
    """Mehrere Positionen auf einmal, z. B. nach Drehen/Spiegeln des Grundrisses."""
    for p in items:
        place(p.id, Place(floor=p.floor, x=p.x, y=p.y))
    return {"ok": True, "count": len(items)}


@app.delete("/api/placement/{aid}")
def unplace(aid: int):
    db.ex("DELETE FROM placement WHERE asset_id=?", (aid,))
    return {"ok": True}


# ------------------------------------------------------------------ Logischer Baum
@app.get("/api/tree")
def tree():
    assets = {a["id"]: a for a in _assets()}
    children: dict[int | None, list] = {}
    for a in assets.values():
        parent = a["parent_id"] if a["parent_id"] in assets else None
        children.setdefault(parent, []).append(a)

    def node(a, depth=0, seen=frozenset()):
        kids = [] if a["id"] in seen or depth > 20 else sorted(children.get(a["id"], []), key=_ip_key)
        return {
            "id": a["id"], "name": a["display_name"], "type": a["type"], "type_label": a["type_label"],
            "ip": a["ip"], "online": a["online"], "port": a["parent_port"], "link_source": a["link_source"],
            "vendor": a["vendor"], "model": a["model"],
            "children": [node(k, depth + 1, seen | {a["id"]}) for k in kids],
        }

    gw = db.get_setting("gateway_asset_id")
    roots = sorted(children.get(None, []), key=lambda a: (a["id"] != gw, _ip_key(a)))
    return [node(r) for r in roots]


# ------------------------------------------------------------------ Scan
@app.post("/api/scan")
def start_scan():
    if not scanner.start():
        raise HTTPException(409, "Es läuft bereits ein Scan")
    return {"ok": True}


# ------------------------------------------------------------------ Fritzbox: Version und verfügbare Funktionen
@app.get("/api/fritz")
def fritz_caps():
    return fritzcaps.summary()


_fritz_check_lock = threading.Lock()


@app.post("/api/fritz/check")
def fritz_check():
    """Alle Fritzbox-Funktionen einmal ausprobieren (dauert je nach Box 5–30 s)."""
    if not _fritz_check_lock.acquire(blocking=False):
        raise HTTPException(409, "Die Prüfung läuft bereits")
    try:
        internet.STATE["_pd_retry"] = 0      # Pro-Gerät-Abfrage danach sofort neu versuchen
        return fritzcaps.check()
    finally:
        _fritz_check_lock.release()


def _fritz_check_background():
    def run():
        if _fritz_check_lock.acquire(blocking=False):
            try:
                internet.STATE["_pd_retry"] = 0
                fritzcaps.check()
            except Exception:
                pass
            finally:
                _fritz_check_lock.release()
    threading.Thread(target=run, daemon=True, name="lananalyser-fritzcheck").start()


@app.get("/api/assets/{aid}/presence")
def asset_presence(aid: int, days: int = 14):
    """Eigene Online-Historie aus den Scans: je Tag, in wie vielen Scans das Gerät gesehen wurde."""
    from datetime import datetime, timedelta, timezone
    days = max(1, min(days, 90))
    today = datetime.now().astimezone().date()
    first = today - timedelta(days=days - 1)
    since = datetime.combine(first, datetime.min.time()).astimezone().astimezone(timezone.utc).isoformat()
    scans = db.q("SELECT id, started FROM scans WHERE started >= ? AND status='fertig'", (since,))
    seen = {r["scan_id"] for r in db.q("SELECT scan_id FROM presence WHERE asset_id=? AND ts >= ?", (aid, since))}
    tracked_since = (db.q1("SELECT MIN(ts) t FROM presence") or {}).get("t")
    # nur Scans zählen, die schon eine Historie geschrieben haben (ältere Scans vor diesem Update nicht)
    recorded = {r["scan_id"] for r in db.q("SELECT DISTINCT scan_id FROM presence WHERE ts >= ?", (since,))}
    per_day: dict[str, list[int]] = {}
    for sc in scans:
        try:
            d = datetime.fromisoformat(sc["started"]).astimezone().date().isoformat()
        except (TypeError, ValueError):
            continue
        if sc["id"] not in recorded:
            continue
        cnt = per_day.setdefault(d, [0, 0])
        cnt[0] += 1
        cnt[1] += 1 if sc["id"] in seen else 0
    out = []
    for i in range(days):
        d = (first + timedelta(days=i)).isoformat()
        total, hit = per_day.get(d, [0, 0])
        out.append({"day": d, "scans": total, "seen": hit})
    total = sum(x["scans"] for x in out)
    hit = sum(x["seen"] for x in out)
    a = db.q1("SELECT first_seen, last_seen, online FROM assets WHERE id=?", (aid,)) or {}
    return {"days": out, "scans": total, "seen": hit, "ratio": round(hit / total, 3) if total else None,
            "tracked_since": tracked_since, **a}


@app.get("/api/internet")
def internet_status():
    return internet.snapshot()


@app.delete("/api/internet")
def internet_reset():
    internet.reset()
    return {"ok": True}


# ------------------------------------------------------------------ Paketmitschnitt
class CaptureStartIn(BaseModel):
    iface: str
    seconds: int = 30
    filter: str = ""


@app.get("/api/capture")
def capture_overview():
    return {"status": capture.status(), "files": capture.list_captures()}


@app.get("/api/capture/interfaces")
def capture_interfaces(force: bool = False):
    return {"interfaces": capture.interfaces(force=force)}


@app.post("/api/capture/start")
def capture_start(body: CaptureStartIn):
    return capture.start(body.iface, max(2, min(body.seconds, 600)), (body.filter or "").strip())


@app.post("/api/capture/stop")
def capture_stop():
    return capture.stop()


@app.get("/api/capture/view/{name}")
def capture_view(name: str, limit: int = 1000, offset: int = 0):
    return capture.parse_pcap(name, limit=max(1, min(limit, 5000)), offset=max(0, offset))


@app.get("/api/capture/file/{name}")
def capture_file(name: str):
    p = capture.capture_path(name)
    if not p:
        raise HTTPException(404, "Mitschnitt nicht gefunden")
    return FileResponse(p, media_type="application/vnd.tcpdump.pcap", filename=p.name)


@app.delete("/api/capture/{name}")
def capture_delete(name: str):
    return {"ok": capture.delete_capture(name)}


@app.get("/api/scan")
def scan_status():
    last = db.q("SELECT id, started, finished, status, summary, trigger FROM scans ORDER BY id DESC LIMIT 15")
    unread = db.q1("SELECT COUNT(*) n FROM events WHERE seen=0")["n"]
    enabled = db.get_setting("schedule_enabled", True)
    nxt = schedule.next_runs(schedule.rules(), 1) if enabled else []
    return {**scanner.STATE, "history": last, "unread": unread, "next_run": nxt[0] if nxt else None,
            "schedule_skipped": schedule.STATE["skipped"]}


# ------------------------------------------------------------------ Zeitplan
class ScheduleIn(BaseModel):
    enabled: bool = True
    rules: list[dict] = []


def _schedule_out():
    rules = schedule.rules()
    enabled = db.get_setting("schedule_enabled", True)
    return {"enabled": enabled, "rules": rules, "next": schedule.next_runs(rules, 6) if enabled else [],
            "days": schedule.DAYS, "intervals": schedule.INTERVALS}


@app.get("/api/schedule")
def get_schedule():
    return _schedule_out()


@app.put("/api/schedule")
def put_schedule(s: ScheduleIn):
    try:
        rules = schedule.clean(s.rules)
    except (ValueError, TypeError) as e:
        raise HTTPException(400, str(e))
    db.set_setting("schedules", rules)
    db.set_setting("schedule_enabled", s.enabled)
    return _schedule_out()


@app.post("/api/schedule/preview")
def preview_schedule(s: ScheduleIn):
    try:
        return {"next": schedule.next_runs(schedule.clean(s.rules), 6)}
    except (ValueError, TypeError) as e:
        raise HTTPException(400, str(e))


# ------------------------------------------------------------------ Meldungen
@app.get("/api/events")
def list_events(kind: str | None = None, asset_id: int | None = None, limit: int = 300):
    sql = ("SELECT e.*, COALESCE(a.custom_name, a.name) AS asset_name, a.type AS asset_type FROM events e"
           " LEFT JOIN assets a ON a.id = e.asset_id WHERE 1=1")
    args: list = []
    if kind:
        sql += " AND e.kind=?"
        args.append(kind)
    if asset_id:
        sql += " AND e.asset_id=?"
        args.append(asset_id)
    rows = db.q(sql + " ORDER BY e.id DESC LIMIT ?", args + [min(limit, 2000)])
    for r in rows:
        r["data"] = json.loads(r["data"]) if r["data"] else None
    cfg = {k: events.cfg(k) for k in events.DEFAULTS}
    return {"events": rows, "kinds": events.KINDS, "unread": db.q1("SELECT COUNT(*) n FROM events WHERE seen=0")["n"], "config": cfg}


@app.post("/api/events/seen")
def events_seen():
    db.ex("UPDATE events SET seen=1 WHERE seen=0")
    return {"ok": True}


@app.delete("/api/events")
def events_clear():
    db.ex("DELETE FROM events")
    return {"ok": True}


class EventCfgIn(BaseModel):
    events_enabled: list[str] | None = None
    offline_after_min: int | None = None
    disk_free_percent: int | None = None
    events_keep_days: int | None = None


@app.put("/api/events/config")
def events_config(c: EventCfgIn):
    data = c.model_dump(exclude_unset=True)
    if "events_enabled" in data:
        data["events_enabled"] = [k for k in data["events_enabled"] if k in events.KINDS]
    for k, lo, hi in (("offline_after_min", 0, 10080), ("disk_free_percent", 0, 50), ("events_keep_days", 1, 3650)):
        if k in data and not lo <= data[k] <= hi:
            raise HTTPException(400, f"{k} muss zwischen {lo} und {hi} liegen")
    for k, v in data.items():
        db.set_setting(k, v)
    return {k: events.cfg(k) for k in events.DEFAULTS}


# ------------------------------------------------------------------ Einstellungen
class SettingsIn(BaseModel):
    networks: list[str] | None = None
    fritz_enabled: bool | None = None
    fritz_host: str | None = None
    fritz_user: str | None = None
    fritz_password: str | None = None   # nur schreiben; "" löscht
    port_check: bool | None = None
    snmp_enabled: bool | None = None
    windows_enabled: bool | None = None
    windows_user: str | None = None
    windows_password: str | None = None   # nur schreiben
    windows_missing_updates: bool | None = None
    internet_enabled: bool | None = None
    internet_interval: int | None = None
    internet_perdevice: bool | None = None
    fritz_simulate: str | None = None
    snmp_communities: list[str] | None = None   # nur schreiben; [] = zurück auf "public"
    floors: list[dict] | None = None   # [{"id": 0, "name": "Keller"}, …] in Anzeigereihenfolge; neue Etagen ohne id
    floorplan: list[list[float]] | None = None
    walls: dict[str, list[dict]] | None = None


def _clean_floors(floors: list[dict]) -> list[dict]:
    """Etagen prüfen, neuen Etagen eine ID geben und Daten gelöschter Etagen entfernen."""
    if not floors:
        raise HTTPException(400, "Es muss mindestens eine Etage geben")
    if len(floors) > 20:
        raise HTTPException(400, "Höchstens 20 Etagen")
    old_ids = {f["id"] for f in scanner.settings()["floors"]}
    used = {int(f["id"]) for f in floors if f.get("id") is not None}
    next_id = max(used | old_ids | {-1}) + 1
    out = []
    for i, f in enumerate(floors):
        name = str(f.get("name") or "").strip() or f"Etage {i + 1}"
        fid = f.get("id")
        if fid is None:
            fid, next_id = next_id, next_id + 1
        out.append({"id": int(fid), "name": name[:40]})
    if len({f["id"] for f in out}) != len(out):
        raise HTTPException(400, "Doppelte Etagen-ID")
    removed = old_ids - {f["id"] for f in out}
    if removed:
        marks = ",".join("?" * len(removed))
        db.ex(f"DELETE FROM placement WHERE floor IN ({marks})", list(removed))
        walls = db.get_setting("walls", {}) or {}
        db.set_setting("walls", {k: v for k, v in walls.items() if int(k) not in removed})
    return out


@app.get("/api/settings")
def get_settings():
    s = scanner.settings()
    s["fritz_password_set"] = secretstore.has_secret("fritz_password")
    comms = [c for c in (secretstore.get_secret("snmp_communities") or "").split("\n") if c]
    s["snmp_communities_count"] = len(comms)
    s["windows_password_set"] = secretstore.has_secret("windows_password")
    s["fritz_caps"] = fritzcaps.summary()
    return s


@app.put("/api/settings")
def put_settings(s: SettingsIn):
    data = s.model_dump(exclude_unset=True)
    if "networks" in data:
        nets = []
        for n in data["networks"]:
            n = n.strip()
            if not n:
                continue
            try:
                net = ipaddress.ip_network(n, strict=False)
            except ValueError:
                raise HTTPException(400, f"Ungültiges Netz: {n}")
            if net.num_addresses > 4096:
                raise HTTPException(400, f"Netz {n} ist zu groß (max. /20)")
            nets.append(str(net))
        data["networks"] = nets
    if "fritz_simulate" in data and data["fritz_simulate"] not in fritzcaps.SIMULATE:
        raise HTTPException(400, "Unbekannter Testmodus")
    if "internet_interval" in data:
        data["internet_interval"] = max(2, min(60, int(data["internet_interval"])))
    if "floors" in data:
        data["floors"] = _clean_floors(data["floors"])
    if "floorplan" in data and len(data["floorplan"]) < 3:
        raise HTTPException(400, "Der Umriss braucht mindestens 3 Punkte")
    if "walls" in data:
        clean = {}
        for floor, items in (data["walls"] or {}).items():
            out = []
            for w in items:
                pts = [[round(float(x), 1), round(float(y), 1)] for x, y in w.get("points", [])][:2000]
                if len(pts) >= 2:
                    out.append({"points": pts, "kind": "line" if w.get("kind") == "line" else "wall"})
            clean[str(int(floor))] = out
        data["walls"] = clean
    if "snmp_communities" in data:
        comms = [c.strip() for c in data.pop("snmp_communities") or [] if c.strip()][:10]
        secretstore.set_secret("snmp_communities", "\n".join(comms))
    if "windows_password" in data:
        secretstore.set_secret("windows_password", data.pop("windows_password"))
    fritz_pw_changed = "fritz_password" in data
    if fritz_pw_changed:
        secretstore.set_secret("fritz_password", data.pop("fritz_password"))
    fritz_changed = fritz_pw_changed or any(
        k in data and data[k] != db.get_setting(k, scanner.DEFAULTS[k]) for k in ("fritz_enabled", "fritz_host", "fritz_user", "fritz_simulate"))
    for k, v in data.items():
        db.set_setting(k, v)
    if fritz_changed:
        capture._iface_cache = None
        _fritz_check_background()   # Version und Funktionen der (neuen) Fritzbox gleich prüfen
    return get_settings()


# ------------------------------------------------------------------ Sicherung / Leeren / Wiederherstellen
class BackupIn(BaseModel):
    label: str = ""
    clear: bool = False      # nach der Sicherung Geräte und Verlauf leeren


class BackupDirIn(BaseModel):
    dir: str = ""            # leer = Standardordner


def _not_busy():
    if scanner.STATE.get("running"):
        raise HTTPException(409, "Gerade läuft ein Scan. Bitte warten, bis er fertig ist.")
    if capture.STATE.get("running"):
        raise HTTPException(409, "Gerade läuft ein Paketmitschnitt. Bitte zuerst beenden.")
    if any(v.get("running") for v in scanner.INV_STATE.values()):
        raise HTTPException(409, "Gerade läuft ein Windows-Inventar. Bitte warten.")


@app.get("/api/backups")
def backups_list():
    return backup.list_all()


@app.post("/api/backups")
def backups_create(b: BackupIn):
    if b.clear:
        _not_busy()
    try:
        info = backup.create(b.label, kind="vor-leeren" if b.clear else "manuell")
    except OSError as e:
        raise HTTPException(400, f"Sicherung konnte nicht geschrieben werden: {e}")
    if b.clear:
        backup.clear()
    return {"backup": info, "cleared": b.clear}


@app.post("/api/backups/{name}/restore")
def backups_restore(name: str):
    _not_busy()
    try:
        return backup.restore(name)
    except (ValueError, FileNotFoundError) as e:
        raise HTTPException(400, str(e))


@app.get("/api/backups/{name}/download")
def backups_download(name: str):
    try:
        return FileResponse(backup.path_of(name), media_type="application/zip", filename=name)
    except (ValueError, FileNotFoundError) as e:
        raise HTTPException(404, str(e))


@app.delete("/api/backups/{name}")
def backups_delete(name: str):
    try:
        backup.delete(name)
    except (ValueError, FileNotFoundError) as e:
        raise HTTPException(404, str(e))
    return {"ok": True}


@app.put("/api/backups/dir")
def backups_set_dir(b: BackupDirIn):
    d = b.dir.strip().strip('"')
    if d:
        p = Path(d).expanduser()
        if not p.is_absolute():
            raise HTTPException(400, "Bitte einen vollständigen Pfad angeben, z. B. D:\\Sicherungen\\LanAnalyser.")
        try:
            p.mkdir(parents=True, exist_ok=True)
            probe = p / ".lananalyser-test"
            probe.write_text("ok")
            probe.unlink()
        except OSError as e:
            raise HTTPException(400, f"In diesen Ordner kann nicht geschrieben werden: {e}")
    db.set_setting("backup_dir", d)
    return backup.list_all()


# ------------------------------------------------------------------ Oberfläche
app.mount("/static", StaticFiles(directory=WEB), name="static")


MANUAL = "LanAnalyser-Bedienungsanleitung.pdf"


@app.get("/handbuch")
def handbuch():
    # liegt im Hauptordner (neben app); im Docker-Container ggf. im Ordner app selbst
    for p in (WEB.parent.parent / MANUAL, WEB.parent / MANUAL):
        if p.is_file():
            return FileResponse(p, media_type="application/pdf", filename=MANUAL, content_disposition_type="inline")
    raise HTTPException(404, "Die Bedienungsanleitung (LanAnalyser-Bedienungsanleitung.pdf) wurde nicht gefunden.")


@app.get("/")
def index():
    return FileResponse(WEB / "index.html")
