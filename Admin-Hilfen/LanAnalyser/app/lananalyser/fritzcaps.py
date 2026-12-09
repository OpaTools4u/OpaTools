"""Was kann die Fritzbox? FRITZ!OS-Version erkennen und je Funktion festhalten, ob sie geht.

LanAnalyser ist mit FRITZ!OS 8.40 entwickelt und getestet. Ältere Versionen (oder gar keine Fritzbox)
sollen nicht zu Fehlern führen: Die Geräteerkennung läuft dann über die eigenen Wege
(Ping/ARP, Hersteller, DNS/NetBIOS, mDNS, SSDP, Port-Check, SNMP, Windows-Inventar), und Funktionen,
die nur der Router liefern kann, zeigt die Oberfläche als „benötigt FRITZ!OS 8.40“ an.

Wir verlassen uns dabei nicht allein auf die Versionsnummer: Jede Funktion wird tatsächlich
ausprobiert. Die Version dient nur dazu, eine verständliche Begründung anzuzeigen.
"""
from __future__ import annotations

import re

from . import db

MIN_VERSION = (8, 40)
MIN_TEXT = "FRITZ!OS 8.40"

# Reihenfolge = Anzeige in den Einstellungen
FEATURES: dict[str, dict] = {
    "hosts":          {"label": "Geräteliste der Fritzbox (Namen, auch schlafende Handys)",
                       "fallback": "Geräte werden per Ping/ARP gefunden, Namen über DNS, NetBIOS, mDNS und UPnP."},
    "wlan":           {"label": "LAN/WLAN-Zuordnung je Gerät",
                       "fallback": "Verbindungsart bleibt leer; Switch-Ports kommen per SNMP."},
    "mesh":           {"label": "Mesh-Topologie (Repeater, Ports, Switches)",
                       "fallback": "Geräte hängen in der logischen Ansicht direkt am Router; Switch-Ports per SNMP oder von Hand."},
    "traffic_total":  {"label": "Internet-Auslastung gesamt",
                       "fallback": "Ohne Router nicht messbar."},
    "traffic_device": {"label": "Internet-Verbrauch pro Gerät",
                       "fallback": "Ohne Router nicht messbar (nur mit Switch-Port-Spiegelung)."},
    "capture":        {"label": "Paketmitschnitt",
                       "fallback": "Ohne Router nur mit Switch-Port-Spiegelung und Wireshark."},
}

KEY = "fritz_caps"

# ---------------------------------------------------------------- Testmodus (Admin)
# Damit sich die Ausweichwege mit einer aktuellen Box testen lassen, kann eine ältere FRITZ!OS-Version oder
# „keine Fritzbox“ vorgetäuscht werden. Gesperrte Funktionen werden dann gar nicht erst abgefragt.
SIMULATE = {
    "off":  {"label": "aus (echte Fritzbox)"},
    "old":  {"label": "FRITZ!OS 7.29 vortäuschen", "version": "7.29", "firmware": "113.07.29 (Testmodus)",
             "blocked": ("mesh", "traffic_device", "capture")},
    "none": {"label": "keine Fritzbox vortäuschen", "blocked": tuple(FEATURES)},
}


def simulate() -> str:
    m = db.get_setting("fritz_simulate", "off")
    return m if m in SIMULATE else "off"


def blocked(feature: str) -> bool:
    """True, wenn der Testmodus diese Funktion sperrt."""
    return feature in SIMULATE[simulate()].get("blocked", ())


class Simulated(RuntimeError):
    pass


def guard(feature: str) -> None:
    """Vor einer Fritzbox-Abfrage aufrufen: wirft im Testmodus, als wäre die Funktion nicht vorhanden."""
    if blocked(feature):
        raise Simulated("Testmodus: " + SIMULATE[simulate()]["label"])


# ---------------------------------------------------------------- Version
def parse_version(fw: str | None) -> tuple[int, int] | None:
    """'272.08.40-138197' -> (8, 40); '113.07.57' -> (7, 57); '8.40' -> (8, 40)."""
    if not fw:
        return None
    s = str(fw).strip()
    m = re.match(r"^\d{2,3}\.(\d{1,2})\.(\d{2})(?:\D|$)", s)      # TR-064: <Hardware>.<Major>.<Minor>[-Build]
    if not m:
        m = re.match(r"^(?:FRITZ!OS\s*)?(\d{1,2})\.(\d{2})(?:\D|$)", s, re.I)
    if not m:
        return None
    return int(m.group(1)), int(m.group(2))


def version_text(v: tuple[int, int] | None) -> str | None:
    return f"{v[0]}.{v[1]:02d}" if v else None


# ---------------------------------------------------------------- gespeicherter Zustand
def get() -> dict:
    c = db.get_setting(KEY, None) or {}
    c.setdefault("features", {})
    return c


def _save(c: dict) -> None:
    db.set_setting(KEY, c)


def record_box(box: dict | None, reachable: bool, error: str | None = None) -> dict:
    c = get()
    c["checked"] = db.now()
    c["reachable"] = bool(reachable)
    c["error"] = (error or None) and str(error)[:200]
    if box and simulate() == "old":
        box = {**box, "firmware": SIMULATE["old"]["firmware"]}
    if box:
        v = parse_version(box.get("firmware"))
        c.update(model=box.get("model") or c.get("model"), firmware=box.get("firmware") or c.get("firmware"),
                 version=version_text(v) or c.get("version"))
    c["old"] = is_old(c)
    _save(c)
    return c


def mark(feature: str, ok: bool, note: str | None = None) -> None:
    c = get()
    prev = c["features"].get(feature) or {}
    new = {"ok": bool(ok), "note": (note or None) and str(note)[:200], "ts": db.now()}
    if prev.get("ok") == new["ok"] and prev.get("note") == new["note"]:
        return  # nichts geändert, Datenbank nicht bei jedem Takt beschreiben
    c["features"][feature] = new
    _save(c)


def is_old(c: dict | None = None) -> bool:
    c = c if c is not None else get()
    v = parse_version(c.get("version"))
    return bool(v and v < MIN_VERSION)


def available(feature: str) -> bool | None:
    """True/False = zuletzt geprüft, None = noch unbekannt."""
    if not db.get_setting("fritz_enabled", True):
        return False
    f = get()["features"].get(feature)
    return None if f is None else bool(f.get("ok"))


def reason(feature: str, c: dict | None = None) -> str:
    """Verständliche Begründung, warum eine Funktion nicht verfügbar ist."""
    c = c if c is not None else get()
    if not db.get_setting("fritz_enabled", True):
        return "Fritzbox-Abfrage ist in den Einstellungen ausgeschaltet."
    pre = "Testmodus – " if blocked(feature) else ""
    if simulate() == "none":
        return pre + "Keine Fritzbox erreichbar (vorgetäuscht)."
    if blocked(feature) and simulate() == "old":
        return pre + f"Benötigt {MIN_TEXT} oder neuer – deine {c.get('model') or 'Fritzbox'} hat (angeblich) FRITZ!OS {SIMULATE['old']['version']}."
    if c.get("checked") and not c.get("reachable"):
        return "Keine Fritzbox erreichbar oder Anmeldung fehlgeschlagen (Adresse, Benutzer und Passwort in den Einstellungen prüfen)."
    f = c["features"].get(feature) or {}
    if f.get("note") == "Fritzbox nicht erreichbar":
        return "Fritzbox gerade nicht erreichbar (Adresse, Benutzer und Passwort in den Einstellungen prüfen)."
    if is_old(c):
        return f"Benötigt {MIN_TEXT} oder neuer – deine {c.get('model') or 'Fritzbox'} hat FRITZ!OS {c.get('version')}."
    f = c["features"].get(feature) or {}
    return f.get("note") or "Von der Fritzbox nicht geliefert."


def summary() -> dict:
    """Für die Oberfläche: Box, Version und je Funktion verfügbar/Begründung/Ersatzweg."""
    c = get()
    enabled = db.get_setting("fritz_enabled", True)
    feats = []
    for key, meta in FEATURES.items():
        f = c["features"].get(key)
        ok = False if not enabled or blocked(key) else (None if f is None else bool(f.get("ok")))
        feats.append({"key": key, "label": meta["label"], "ok": ok,
                      "reason": None if ok else (reason(key, c) if ok is False else "noch nicht geprüft"),
                      "fallback": meta["fallback"]})
    sim = simulate()
    version = SIMULATE["old"]["version"] if sim == "old" else c.get("version")
    return {"enabled": enabled, "checked": c.get("checked"), "reachable": False if sim == "none" else c.get("reachable"),
            "error": "Testmodus: keine Fritzbox" if sim == "none" else c.get("error"), "model": c.get("model"),
            "firmware": SIMULATE["old"]["firmware"] if sim == "old" else c.get("firmware"),
            "version": version, "old": sim == "old" or is_old(c), "min_version": MIN_TEXT, "features": feats,
            "simulate": simulate(), "simulate_label": SIMULATE[simulate()]["label"],
            "simulate_options": [{"key": k, "label": v["label"]} for k, v in SIMULATE.items()]}


# ---------------------------------------------------------------- Komplettprüfung (Knopf „Fritzbox prüfen“)
def check() -> dict:
    """Probiert alle Fritzbox-Funktionen einmal aus und speichert das Ergebnis. Synchron (Thread)."""
    from . import secretstore
    from .collectors import fritz_traffic as ft

    host = db.get_setting("fritz_host", "fritz.box")
    user = db.get_setting("fritz_user", "")
    pw = secretstore.get_secret("fritz_password") or ""
    if not db.get_setting("fritz_enabled", True):
        return summary()

    try:
        fb = collect(host, user, pw)
    except Exception as e:
        record_box(None, False, str(e))
        for k in FEATURES:
            mark(k, False, "Fritzbox nicht erreichbar")
        return summary()
    record_box(fb.get("box"), True)
    record_from_collect(fb)

    try:
        guard("traffic_total")
        fc = ft.connection(host, user, pw)
        t = ft.total(fc)
        mark("traffic_total", not t.get("error"), t.get("error"))
    except Exception as e:
        mark("traffic_total", False, str(e))

    try:
        guard("traffic_device")
        pd = ft.per_device(host, user, pw)
        ok = any(d.get("type") == "device" for d in pd.get("devices", []))
        mark("traffic_device", ok, None if ok else "Die Fritzbox liefert keine Geräte im Online-Monitor.")
    except Exception as e:
        mark("traffic_device", False, _short(e))

    try:
        from . import capture
        ifs = capture.interfaces(force=True)
        ok = any(i.get("id") for i in ifs)
        mark("capture", ok, None if ok else (ifs[0].get("error") if ifs else "keine Schnittstellen"))
    except Exception as e:
        mark("capture", False, _short(e))
    return summary()


def collect(host: str, user: str | None, password: str | None) -> dict:
    """fritzbox.collect() mit Testmodus: „keine Fritzbox“ wirft, „7.29“ lässt die Mesh-Liste weg."""
    from .collectors import fritzbox
    guard("hosts")
    fb = fritzbox.collect(host, user, password)
    if blocked("mesh"):
        fb["mesh"] = None
        fb["errors"].append("Mesh-Topologie: Testmodus (vorgetäuschtes älteres FRITZ!OS)")
    if blocked("wlan"):
        for h in fb["hosts"]:
            h["interface"] = None
    return fb


def record_from_collect(fb: dict) -> None:
    """Ergebnis von fritzbox.collect() (beim Scan) auf die Funktionen abbilden."""
    errs = " ".join(fb.get("errors") or [])
    hosts = fb.get("hosts") or []
    mark("hosts", bool(hosts) and "Hostliste" not in errs,
         None if hosts else (_after(errs, "Hostliste") or "Hostliste leer"))
    mark("wlan", any(h.get("interface") for h in hosts),
         None if any(h.get("interface") for h in hosts) else "Die Fritzbox meldet keine Verbindungsart je Gerät.")
    mesh = fb.get("mesh")
    mark("mesh", bool(mesh and mesh.get("nodes")),
         None if mesh else (_after(errs, "Mesh-Topologie") or "keine Mesh-Liste"))


def _after(errs: str, prefix: str) -> str | None:
    i = errs.find(prefix + ":")
    return errs[i + len(prefix) + 1:].strip()[:150] if i >= 0 else None


def _short(e: Exception) -> str:
    code = getattr(e, "code", None)
    if code in (400, 404):
        return f"Schnittstelle fehlt in dieser FRITZ!OS-Version (HTTP {code})."
    return str(e)[:150]
