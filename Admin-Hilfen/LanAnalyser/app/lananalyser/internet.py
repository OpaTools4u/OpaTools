"""Internet-Auslastung: tastet die Fritzbox regelmäßig ab, hält eine Live-Grafik der Gesamtverbindung
und summiert den Verbrauch pro Gerät auf (die Fritzbox selbst speichert keinen Pro-Gerät-Verbrauch)."""
from __future__ import annotations

import threading
import time
from datetime import datetime

from . import db, fritzcaps, secretstore
from .collectors import fritz_traffic as ft

# Live-Zustand (nur im Speicher)
STATE: dict = {
    "total": {},           # letzte Gesamtwerte
    "graph": [],           # [{t, down_bps, up_bps}] der letzten Minuten
    "devices": {},         # dev_key -> {name, ip, down_bps, up_bps, asset_id}
    "perdevice_ok": None,  # None = noch nicht versucht, True/False = letzter Versuch
    "note": None,          # Hinweis/Fehler zum Pro-Gerät-Teil
    "error": None,         # Fehler Gesamtverbindung
    "last": None,          # Zeitpunkt der letzten Abtastung
}
GRAPH_MAX = 180           # z. B. 180 × 3 s ≈ 9 Minuten
_started = False
_fc = None


def _cfg() -> dict:
    return {
        "enabled": db.get_setting("internet_enabled", False),
        "interval": max(2, int(db.get_setting("internet_interval", 3) or 3)),
        "perdevice": db.get_setting("internet_perdevice", True),
        "host": db.get_setting("fritz_host", "fritz.box"),
        "user": db.get_setting("fritz_user", ""),
    }


def _today() -> str:
    return datetime.now().strftime("%Y-%m-%d")


def _asset_by_mac(mac: str | None):
    """(asset_id, Anzeigename) zu einer MAC – über die von LanAnalyser erfassten Geräte."""
    if not mac:
        return None, None
    row = db.q1("SELECT a.id AS id, COALESCE(a.custom_name, a.name) AS name "
                "FROM interfaces i JOIN assets a ON a.id = i.asset_id WHERE i.mac = ? LIMIT 1", (mac,))
    return (row["id"], row["name"]) if row else (None, None)


def _add_traffic(dev_key: str, down: int, up: int) -> None:
    db.ex("INSERT INTO traffic(dev_key, day, down, up) VALUES(?,?,?,?) "
          "ON CONFLICT(dev_key, day) DO UPDATE SET down=down+excluded.down, up=up+excluded.up",
          (dev_key, _today(), int(down), int(up)))


def _sample(cfg: dict) -> None:
    global _fc
    fritzcaps.guard("traffic_total")
    if _fc is None:
        _fc = ft.connection(cfg["host"], cfg["user"], secretstore.get_secret("fritz_password") or "")
    t = ft.total(_fc)
    now = time.time()
    # Wenn die Box keine fertige Rate liefert (GetAddonInfos fehlt), aus der Zähler-Differenz rechnen.
    if t.get("down_bps") is None and t.get("total_recv") is not None:
        prev = STATE.get("_prev")
        if prev and now > prev["t"]:
            dt = now - prev["t"]
            dr = (t.get("total_recv") or 0) - prev["recv"]
            du = (t.get("total_sent") or 0) - prev["sent"]
            # negativ = 32-Bit-Überlauf oder Box-Neustart -> diesen Takt als 0 werten
            t["down_bps"] = int(max(0, dr) / dt * 8)
            t["up_bps"] = int(max(0, du) / dt * 8)
        else:
            t["down_bps"] = t["up_bps"] = 0
    if t.get("total_recv") is not None:
        STATE["_prev"] = {"t": now, "recv": t.get("total_recv") or 0, "sent": t.get("total_sent") or 0}
    STATE["total"] = t
    STATE["error"] = t.get("error")
    fritzcaps.mark("traffic_total", not t.get("error"), t.get("error"))
    STATE["graph"].append({"t": now, "down_bps": t.get("down_bps") or 0, "up_bps": t.get("up_bps") or 0})
    STATE["graph"] = STATE["graph"][-GRAPH_MAX:]

    # Pro-Gerät-Werte kommen aus der REST-Schnittstelle neuer FRITZ!OS-Versionen. Fehlt sie, nicht bei jedem
    # Takt erneut anfragen, sondern nur alle paar Minuten nachsehen (z. B. nach einem Fritzbox-Update).
    retry_ok = now >= STATE.get("_pd_retry", 0)
    if cfg["perdevice"] and not retry_ok:
        STATE["perdevice_ok"] = False
        STATE["note"] = "Pro-Gerät-Verbrauch nicht verfügbar: " + fritzcaps.reason("traffic_device")
    elif cfg["perdevice"]:
        try:
            fritzcaps.guard("traffic_device")
            pd = ft.per_device(cfg["host"], cfg["user"], secretstore.get_secret("fritz_password") or "",
                               STATE.get("_sid"))
            STATE["_sid"] = pd.get("sid")           # Sitzung wiederverwenden (nicht bei jedem Takt neu anmelden)
            STATE["perdevice_ok"] = True
            STATE["note"] = pd.get("note")
            STATE["_pd_retry"] = 0
            fritzcaps.mark("traffic_device", True)
            live_keys = set()
            for d in pd["devices"]:
                typ = d.get("type")
                if typ == "own":
                    continue                        # Gesamtwert der Box – würde doppelt zählen
                mac = d.get("mac")
                if typ == "other":
                    key, name, aid = "other", "Sonstiger Datenfluss", None
                elif mac:
                    aid, nm = _asset_by_mac(mac)
                    key = "mac:" + mac
                    name = nm or d.get("landevice") or mac
                else:
                    continue                        # Gerät ohne MAC (nicht zuordenbar) überspringen
                live_keys.add(key)
                down_bps = d.get("down_bps") or 0
                up_bps = d.get("up_bps") or 0
                down_bytes = int(down_bps / 8 * cfg["interval"])
                up_bytes = int(up_bps / 8 * cfg["interval"])
                if down_bytes or up_bytes:
                    _add_traffic(key, down_bytes, up_bytes)
                STATE["devices"][key] = {"name": name, "mac": mac, "asset_id": aid,
                                         "down_bps": down_bps, "up_bps": up_bps}
            # Live-Raten der gerade nicht aktiven Geräte auf 0 setzen
            for k, v in STATE["devices"].items():
                if k not in live_keys:
                    v["down_bps"] = v["up_bps"] = 0
        except Exception as e:
            STATE["perdevice_ok"] = False
            STATE["_pd_retry"] = now + 300
            fritzcaps.mark("traffic_device", False, fritzcaps._short(e))
            STATE["note"] = "Pro-Gerät-Verbrauch nicht verfügbar: " + fritzcaps.reason("traffic_device")
    STATE["last"] = now


def _loop() -> None:
    global _fc
    while True:
        cfg = _cfg()
        if cfg["enabled"] and db.get_setting("fritz_enabled", True):
            try:
                _sample(cfg)
            except Exception as e:
                if isinstance(e, fritzcaps.Simulated):
                    STATE["error"] = str(e)
                    fritzcaps.mark("traffic_total", False, str(e))
                else:
                    STATE["error"] = "Fritzbox nicht erreichbar: " + str(e)[:250]
                    fritzcaps.mark("traffic_total", False, "Fritzbox nicht erreichbar")
                _fc = None  # Verbindung neu aufbauen
                time.sleep(30)  # ohne Fritzbox nicht im Sekundentakt neu versuchen
        else:
            STATE["last"] = None
        time.sleep(_cfg()["interval"])


def start_thread() -> None:
    global _started
    if _started:
        return
    _started = True
    threading.Thread(target=_loop, daemon=True, name="lananalyser-internet").start()


def _fmt_total(dev_key: str) -> dict:
    row = db.q1("SELECT COALESCE(SUM(down),0) d, COALESCE(SUM(up),0) u FROM traffic WHERE dev_key=?", (dev_key,))
    today = db.q1("SELECT down d, up u FROM traffic WHERE dev_key=? AND day=?", (dev_key, _today())) or {"d": 0, "u": 0}
    return {"total_down": row["d"], "total_up": row["u"], "today_down": today["d"], "today_up": today["u"]}


def snapshot() -> dict:
    cfg = _cfg()
    devices = []
    # alle je gesehenen Geräte (aus der Verbrauchstabelle) plus aktuelle Live-Raten
    keys = {r["dev_key"] for r in db.q("SELECT DISTINCT dev_key FROM traffic")}
    keys |= set(STATE["devices"].keys())
    for key in keys:
        live = STATE["devices"].get(key, {})
        name = live.get("name")
        aid = live.get("asset_id")
        mac = live.get("mac")
        if not name:
            if key == "other":
                name = "Sonstiger Datenfluss"
            elif key.startswith("mac:"):
                mac = key[4:]
                aid, nm = _asset_by_mac(mac)
                name = nm or mac
            else:
                name = key
        devices.append({"key": key, "name": name, "mac": mac, "asset_id": aid,
                        "down_bps": live.get("down_bps", 0), "up_bps": live.get("up_bps", 0), **_fmt_total(key)})
    devices.sort(key=lambda d: d["today_down"] + d["today_up"], reverse=True)
    return {
        "enabled": cfg["enabled"], "perdevice": cfg["perdevice"], "perdevice_ok": STATE["perdevice_ok"],
        "interval": cfg["interval"], "running": STATE["last"] is not None,
        "total": STATE["total"], "graph": STATE["graph"], "devices": devices,
        "note": STATE["note"], "error": STATE["error"],
        "caps": {k: {"ok": fritzcaps.available(k), "reason": fritzcaps.reason(k)} for k in ("traffic_total", "traffic_device")},
        "fritz_enabled": db.get_setting("fritz_enabled", True),
    }


def reset() -> None:
    db.ex("DELETE FROM traffic")
    STATE["devices"] = {}
