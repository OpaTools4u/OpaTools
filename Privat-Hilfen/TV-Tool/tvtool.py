#!/usr/bin/env python3
"""TV-Tool: Android-TV-Geraete per ADB analysieren.

Aufruf (ohne Argumente startet ein Menue):
  python tvtool.py list                      Konfigurierte TVs anzeigen
  python tvtool.py add NAME IP               TV hinzufuegen
  python tvtool.py scan [NAME|--all]         TV analysieren, HTML-Bericht erzeugen
  python tvtool.py store NAME PAKET          Play-Store-Seite der App auf dem TV oeffnen
  python tvtool.py remove NAME PAKET         App fuer den Nutzer entfernen (reversibel)
  python tvtool.py restore NAME PAKET        Entfernte System-App wiederherstellen
"""
from __future__ import annotations

import datetime as dt
import html
import json
import re
import shutil
import subprocess
import sys
import webbrowser
from pathlib import Path

BASE = Path(__file__).resolve().parent
DEVICES_FILE = BASE / "devices.json"
KNOWLEDGE_FILE = BASE / "knowledge.json"
REPORTS = BASE / "reports"
SNAPSHOTS = BASE / "snapshots"
FACTORY_DATE = "2009-01-01"
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)  # keine Konsolenfenster aus der App heraus

CAT_LABEL = {
    "keep": "System (behalten)",
    "caution": "Vorsicht",
    "removable": "Entfernbar",
    "usage": "Je nach Nutzung",
    "unknown": "Unbekannt",
}


# --------------------------------------------------------------------- config
def load_json(path: Path, default):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return default


def save_json(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False), encoding="utf-8")


def load_devices() -> dict:
    return load_json(DEVICES_FILE, {"adb": "", "tvs": []})


class AdbMissing(RuntimeError):
    pass


def find_adb(cfg: dict | None = None) -> str:
    cfg = cfg if cfg is not None else load_devices()
    candidates = [cfg.get("adb") or "", str(BASE / "tools" / "platform-tools" / "adb.exe"),
                  str(BASE.parent / "platform-tools" / "adb.exe"), shutil.which("adb") or ""]
    for c in candidates:
        if c and Path(c).exists():
            return c
    raise AdbMissing("adb (Android Platform-Tools) fehlt. Bitte in der App unter „Einrichtung“ laden.")


def get_tv(cfg: dict, name: str) -> dict:
    for tv in cfg["tvs"]:
        if tv["name"].lower() == name.lower():
            return tv
    sys.exit(f"TV '{name}' nicht in devices.json. Vorhanden: {', '.join(t['name'] for t in cfg['tvs']) or '-'}")


def serial(tv: dict) -> str:
    host = tv["host"]
    return host if ":" in host else f"{host}:5555"


# ------------------------------------------------------------------------ adb
class Adb:
    def __init__(self, exe: str, tv: dict):
        self.exe = exe
        self.serial = serial(tv)

    def run(self, *args: str, timeout: int = 60) -> str:
        r = subprocess.run([self.exe, *args], capture_output=True, timeout=timeout, creationflags=NO_WINDOW)
        return r.stdout.decode("utf-8", "replace") + r.stderr.decode("utf-8", "replace")

    def shell(self, cmd: str, timeout: int = 90) -> str:
        r = subprocess.run([self.exe, "-s", self.serial, "shell", cmd], capture_output=True, timeout=timeout, creationflags=NO_WINDOW)
        return r.stdout.decode("utf-8", "replace").replace("\r\n", "\n")

    def install(self, apk: str) -> str:
        r = subprocess.run([self.exe, "-s", self.serial, "install", "-r", apk], capture_output=True,
                           timeout=900, creationflags=NO_WINDOW)
        return (r.stdout.decode("utf-8", "replace") + r.stderr.decode("utf-8", "replace")).strip()

    def connect(self) -> tuple[bool, str]:
        try:
            self.run("connect", self.serial, timeout=15)
            state = self.run("-s", self.serial, "get-state", timeout=15).strip()
        except subprocess.TimeoutExpired:
            return False, "nicht erreichbar (keine Antwort). Ist der TV eingeschaltet und im WLAN/LAN?"
        if state == "device":
            return True, "verbunden"
        if "unauthorized" in state:
            return False, "nicht autorisiert: bitte die Abfrage am TV bestaetigen und erneut starten"
        return False, f"nicht erreichbar ({state or 'keine Antwort'}). TV an? ADB-Debugging aktiv?"


# ------------------------------------------------------------------- collect
def parse_getprop(text: str) -> dict:
    return dict(re.findall(r"^\[([^\]]+)\]: \[(.*)\]$", text, re.M))


def parse_packages(text: str) -> dict:
    text = text.split("Hidden system packages:")[0]
    pkgs: dict[str, dict] = {}
    blocks = re.split(r"^  Package \[", text, flags=re.M)[1:]
    for b in blocks:
        name = b.split("]", 1)[0]
        def g(pat, default=""):
            m = re.search(pat, b, re.M)
            return m.group(1).strip() if m else default
        flags = g(r"^    flags=\[(.*)\]")
        user = g(r"^    User 0: (.*)$")
        enabled = g(r"enabled=(\d)", "0") if user else "0"
        p = {
            "package": name,
            "versionName": g(r"versionName=(.*)$"),
            "versionCode": g(r"versionCode=(\d+)"),
            "targetSdk": g(r"targetSdk=(\d+)"),
            "codePath": g(r"codePath=(.*)$"),
            "firstInstall": g(r"firstInstallTime=(.*)$"),
            "lastUpdate": g(r"lastUpdateTime=(.*)$"),
            "installer": g(r"installerPackageName=(.*)$") or None,
            "system": " SYSTEM " in f" {flags} ",
            "updatedSystem": "UPDATED_SYSTEM_APP" in flags,
            "installed": "installed=true" in user if user else True,
            # enabled: 0=default, 1=enabled, 2=disabled, 3=disabled by user, 4=disabled until used
            "disabled": enabled in ("2", "3", "4"),
        }
        pkgs[name] = p
    return pkgs


def parse_diskstats(text: str) -> dict:
    out: dict = {"apps": {}}
    m = re.search(r"Data-Free: (\d+)K / (\d+)K", text)
    if m:
        out["data_free"], out["data_total"] = int(m.group(1)) * 1024, int(m.group(2)) * 1024
    try:
        names = json.loads(re.search(r"^Package Names: (.*)$", text, re.M).group(1))
        sizes = json.loads(re.search(r"^App Sizes: (.*)$", text, re.M).group(1))
        data = json.loads(re.search(r"^App Data Sizes: (.*)$", text, re.M).group(1))
        cache = json.loads(re.search(r"^Cache Sizes: (.*)$", text, re.M).group(1))
        for n, s, d, c in zip(names, sizes, data, cache):
            out["apps"][n] = {"app": s, "data": d, "cache": c}
    except (AttributeError, json.JSONDecodeError):
        pass
    return out


def parse_meminfo(text: str) -> dict:
    vals = {k: int(v) * 1024 for k, v in re.findall(r"^(\w+):\s+(\d+) kB", text, re.M)}
    return {"total": vals.get("MemTotal", 0), "available": vals.get("MemAvailable", 0)}


def parse_pss(text: str) -> list:
    sect = text.split("Total PSS by process:")[1] if "Total PSS by process:" in text else ""
    sect = re.split(r"\n\s*\n", sect, maxsplit=1)[0]
    procs = []
    for kb, proc in re.findall(r"^\s*([\d,]+)K: (\S+) \(pid", sect, re.M):
        procs.append({"process": proc, "bytes": int(kb.replace(",", "")) * 1024})
    return procs


def collect(adb: Adb) -> dict:
    props = parse_getprop(adb.shell("getprop"))
    settings = {}
    for ns, key in [("global", "window_animation_scale"), ("global", "transition_animation_scale"),
                    ("global", "animator_duration_scale"), ("secure", "install_non_market_apps"),
                    ("global", "package_verifier_enable"), ("global", "stay_on_while_plugged_in")]:
        settings[key] = adb.shell(f"settings get {ns} {key}").strip()
    return {
        "time": dt.datetime.now().isoformat(timespec="seconds"),
        "props": {k: v for k, v in props.items() if k.startswith(("ro.product", "ro.build", "ro.board", "ro.hardware", "persist.sys.locale", "ro.serialno"))},
        "packages": parse_packages(adb.shell("dumpsys package packages", timeout=180)),
        "disk": parse_diskstats(adb.shell("dumpsys diskstats")),
        "mem": parse_meminfo(adb.shell("cat /proc/meminfo")),
        "pss": parse_pss(adb.shell("dumpsys meminfo", timeout=120)),
        "uptime_s": float((adb.shell("cat /proc/uptime").split() or ["0"])[0]),
        "ip": adb.shell("ip -o -4 addr show").strip(),
        "settings": settings,
    }


# ------------------------------------------------------------------- analyse
def to_date(s: str):
    try:
        return dt.datetime.strptime(s[:10], "%Y-%m-%d").date()
    except (ValueError, TypeError):
        return None


def human(n: float) -> str:
    for unit in ("B", "KB", "MB", "GB"):
        if abs(n) < 1024:
            return f"{n:.0f} {unit}" if unit in ("B", "KB") else f"{n:.1f} {unit}"
        n /= 1024
    return f"{n:.1f} TB"


def analyse(data: dict, kb: dict, previous: dict | None) -> dict:
    today = dt.date.today()
    apps_kb = kb.get("apps", {})
    play_updatable = set(kb.get("play_updatable", []))
    props = data["props"]
    recs: list[dict] = []
    updates: list[dict] = []

    def rec(level, title, text, action=None):
        recs.append({"level": level, "title": title, "text": text, "action": action})

    # --- Apps anreichern
    apps = []
    for name, p in data["packages"].items():
        info = apps_kb.get(name, {})
        size = data["disk"]["apps"].get(name, {})
        # Unbekannte System-Pakete sind fast immer Android-Bausteine (Overlays, Provider, Dienste): behalten.
        cat = info.get("category") or ("keep" if p["system"] else "usage")
        note = info.get("note", "") or ("" if info or not p["system"] else "Systemkomponente")
        apps.append({**p, "label": info.get("name", ""), "category": cat, "note": note,
                     "size": size.get("app", 0) + size.get("data", 0), "cache": size.get("cache", 0)})
    apps.sort(key=lambda a: (a["system"], a["package"]))
    user_apps = [a for a in apps if not a["system"]]

    # --- Firmware / Sicherheit
    patch = to_date(props.get("ro.build.version.security_patch", ""))
    android = props.get("ro.build.version.release", "?")
    if patch:
        age = (today - patch).days
        if age > 365:
            rec("hoch", "Sicherheitspatch veraltet",
                f"Stand {patch:%d.%m.%Y} ({age // 30} Monate alt), Android {android}. Unter Einstellungen > Geraeteeinstellungen > Info > "
                "Systemupdate nach Firmware suchen. Kommt nichts mehr, ist das Geraet vom Hersteller nicht mehr versorgt: "
                "dann besonders auf aktuelle Apps (WebView, Play-Dienste) achten.")
        elif age > 120:
            rec("mittel", "Sicherheitspatch aelter als 4 Monate", f"Stand {patch:%d.%m.%Y}. Systemupdate pruefen.")

    # --- Updates
    for a in apps:
        if not a["installed"]:
            continue
        last = to_date(a["lastUpdate"])
        never_updated = a["system"] and not a["updatedSystem"] and a["package"] in play_updatable
        if never_updated:
            updates.append({**a, "reason": "Werksversion, nie aktualisiert", "level": "hoch" if a["package"] in (
                "com.google.android.webview", "com.google.android.gms", "com.android.vending") else "mittel"})
        elif a["installer"] == "com.android.vending" or a["updatedSystem"]:
            if last and (today - last).days > 180:
                updates.append({**a, "reason": f"seit {(today - last).days} Tagen kein Update", "level": "mittel"})
        elif not a["system"] and a["installer"] in (None, "null"):
            updates.append({**a, "reason": "nicht aus dem Play Store: keine automatischen Updates", "level": "info"})
    if any(u["level"] == "hoch" for u in updates):
        rec("hoch", "Wichtige Google-Komponenten veraltet",
            "Im Play Store auf dem TV unter Profil > Apps verwalten > Updates alles aktualisieren. "
            "Aktuelle WebView und Play-Dienste schliessen Sicherheitsluecken, die das alte Android selbst nicht mehr bekommt.")
    if updates:
        rec("mittel" if any(u["level"] != "info" for u in updates) else "info", f"{len(updates)} Apps mit Update-Hinweis",
            "Details im Abschnitt 'Updates'. Tipp: Im Play Store die automatische Aktualisierung einschalten.",
            {"id": "goto", "tab": "updates", "label": "Updates anzeigen"})

    # --- Speicher
    d = data["disk"]
    if d.get("data_total"):
        used = 1 - d["data_free"] / d["data_total"]
        lvl = "hoch" if used > 0.9 else "mittel" if used > 0.75 else None
        if lvl:
            rec(lvl, "Speicher fast voll", f"{used:.0%} belegt. Caches leeren oder ungenutzte Apps entfernen.")
    big_cache = sorted((a for a in apps if a["cache"] > 100 * 1024**2), key=lambda a: -a["cache"])
    if big_cache:
        rec("info", "Grosse App-Caches",
            ", ".join(f"{a['label'] or a['package']} ({human(a['cache'])})" for a in big_cache[:5])
            + ". Kann in den App-Einstellungen geleert werden, falls Speicher knapp wird.")

    # --- RAM
    m = data["mem"]
    if m.get("total"):
        free = m["available"] / m["total"]
        if m["total"] < 2.5 * 1024**3:
            rec("mittel" if free < 0.35 else "info", "Wenig Arbeitsspeicher",
                f"{human(m['total'])} RAM, davon {human(m['available'])} frei ({free:.0%}). Jede Hintergrund-App kostet spuerbar Tempo. "
                "Telemetrie- und ungenutzte Hersteller-Apps zu entfernen hilft hier am meisten.")

    # --- Animationen
    s = data["settings"]
    anim = [s.get(k) for k in ("window_animation_scale", "transition_animation_scale", "animator_duration_scale")]
    if all(v in ("1.0", "null", "", None) for v in anim):
        rec("info", "Animationen verkuerzen",
            "Animationen laufen auf Standard (1x). Auf 0.5x gestellt wirkt die Bedienung deutlich flotter "
            "(Entwickleroptionen oder per ADB: settings put global window_animation_scale 0.5 usw.).",
            {"id": "anim", "value": "0.5", "label": "Auf 0.5x stellen"})

    if s.get("install_non_market_apps") == "1":
        rec("info", "Installation aus unbekannten Quellen erlaubt",
            "Praktisch fuer Kodi-Addons und APKs, aber nur Quellen verwenden, denen du vertraust.")

    # --- Aufraeumen
    removable = [a for a in apps if a["category"] == "removable" and a["installed"]]
    if removable:
        rec("mittel", f"{len(removable)} Apps koennen entfernt werden",
            "Telemetrie, Demos und ungenutzte Extras: " + ", ".join(a["label"] or a["package"] for a in removable)
            + ". Entfernen ist reversibel (nur fuer den Nutzer, die App bleibt im System).",
            {"id": "goto", "tab": "apps", "filter": "removable", "label": "Liste anzeigen"})

    # --- Hintergrund-Speicherfresser
    heavy = [p for p in data["pss"][:12] if p["bytes"] > 60 * 1024**2]

    # --- Aenderungen seit letztem Scan
    changes = []
    if previous:
        old, new = previous.get("packages", {}), data["packages"]
        for n in sorted(set(new) - set(old)):
            changes.append(("neu", n, new[n]["versionName"]))
        for n in sorted(set(old) - set(new)):
            changes.append(("entfernt", n, old[n]["versionName"]))
        for n in sorted(set(new) & set(old)):
            if new[n]["versionCode"] != old[n]["versionCode"]:
                changes.append(("aktualisiert", n, f"{old[n]['versionName']} -> {new[n]['versionName']}"))
            if new[n]["installed"] != old[n]["installed"]:
                changes.append(("installiert" if new[n]["installed"] else "deinstalliert (Nutzer)", n, ""))

    order = {"hoch": 0, "mittel": 1, "info": 2}
    recs.sort(key=lambda r: order[r["level"]])
    updates.sort(key=lambda u: (order[u["level"]], u["package"]))
    return {"apps": apps, "user_apps": user_apps, "recs": recs, "updates": updates,
            "heavy": heavy, "changes": changes, "previous_time": previous.get("time") if previous else None}


# -------------------------------------------------------------------- report
CSS = """
:root{--bg:#f6f7f9;--card:#fff;--text:#1d2330;--muted:#667085;--line:#e4e7ec;--hoch:#d92d20;--mittel:#dc6803;--info:#1570ef;--ok:#079455}
@media (prefers-color-scheme:dark){:root{--bg:#12151b;--card:#1b1f27;--text:#e6e8ec;--muted:#98a2b3;--line:#2c323d}}
*{box-sizing:border-box}body{margin:0;font:15px/1.5 system-ui,Segoe UI,sans-serif;background:var(--bg);color:var(--text)}
main{max-width:1150px;margin:0 auto;padding:24px 16px 60px}h1{margin:0 0 4px;font-size:26px}h2{margin:32px 0 12px;font-size:19px}
.muted{color:var(--muted)}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:12px;margin-top:18px}
.card{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:14px 16px}.k{font-size:12px;color:var(--muted);text-transform:uppercase;letter-spacing:.04em}
.v{font-size:20px;font-weight:600;margin-top:2px}.rec{border-left:4px solid var(--info);margin-bottom:10px}.rec.hoch{border-color:var(--hoch)}.rec.mittel{border-color:var(--mittel)}
.badge{display:inline-block;font-size:12px;font-weight:600;padding:1px 8px;border-radius:99px;color:#fff;background:var(--info);margin-right:6px}
.badge.hoch{background:var(--hoch)}.badge.mittel{background:var(--mittel)}.badge.keep{background:#475467}.badge.caution{background:var(--mittel)}
.badge.removable{background:var(--ok)}.badge.usage{background:var(--info)}.badge.unknown{background:#98a2b3}
.tablewrap{overflow-x:auto;background:var(--card);border:1px solid var(--line);border-radius:10px}
table{border-collapse:collapse;width:100%;font-size:14px}th,td{text-align:left;padding:7px 10px;border-bottom:1px solid var(--line);vertical-align:top}
th{position:sticky;top:0;background:var(--card);font-size:12px;color:var(--muted);text-transform:uppercase}code{font-size:12.5px;color:var(--muted)}
.filters{display:flex;flex-wrap:wrap;gap:8px;margin-bottom:10px}.filters button,.filters input{font:inherit;padding:5px 12px;border-radius:8px;border:1px solid var(--line);background:var(--card);color:var(--text);cursor:pointer}
.filters button.on{background:var(--text);color:var(--bg)}.filters input{cursor:text;min-width:220px}
.off{opacity:.55}
"""

JS = """
const rows=[...document.querySelectorAll('#apps tbody tr')];let cat='all';
function apply(){const q=document.getElementById('q').value.toLowerCase();
rows.forEach(r=>{const ok=(cat==='all'||r.dataset.cat===cat||(cat==='user'&&r.dataset.user==='1'))&&r.textContent.toLowerCase().includes(q);r.style.display=ok?'':'none'})}
document.querySelectorAll('.filters button').forEach(b=>b.onclick=()=>{document.querySelectorAll('.filters button').forEach(x=>x.classList.remove('on'));b.classList.add('on');cat=b.dataset.cat;apply()});
document.getElementById('q').oninput=apply;
"""


def e(s) -> str:
    return html.escape(str(s if s is not None else ""))


def render(tv: dict, data: dict, res: dict) -> str:
    p = data["props"]
    d, m = data["disk"], data["mem"]
    model = f"{p.get('ro.product.manufacturer', '')} {p.get('ro.product.model', '')}".strip()
    cards = [
        ("Geraet", model or "?"),
        ("Android", f"{p.get('ro.build.version.release', '?')} (SDK {p.get('ro.build.version.sdk', '?')})"),
        ("Sicherheitspatch", p.get("ro.build.version.security_patch", "?")),
        ("Firmware-Datum", p.get("ro.build.date", "?")[:24]),
        ("Speicher frei", f"{human(d.get('data_free', 0))} von {human(d.get('data_total', 0))}"),
        ("RAM frei", f"{human(m.get('available', 0))} von {human(m.get('total', 0))}"),
        ("Apps", f"{len(res['user_apps'])} eigene, {len(res['apps']) - len(res['user_apps'])} System"),
        ("Laufzeit", f"{data['uptime_s'] / 86400:.1f} Tage"),
    ]
    h = [f"<!doctype html><html lang='de'><head><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'>"
         f"<title>TV-Bericht {e(tv['name'])}</title><style>{CSS}</style></head><body><main>",
         f"<h1>{e(tv['name'])}</h1><div class='muted'>{e(model)} &middot; {e(serial(tv))} &middot; Scan vom {e(data['time'].replace('T', ' '))}</div>",
         "<div class='grid'>" + "".join(f"<div class='card'><div class='k'>{e(k)}</div><div class='v'>{e(v)}</div></div>" for k, v in cards) + "</div>"]

    h.append("<h2>Empfehlungen</h2>")
    for r in res["recs"] or [{"level": "info", "title": "Alles im gruenen Bereich", "text": ""}]:
        h.append(f"<div class='card rec {r['level']}'><span class='badge {r['level']}'>{e(r['level'])}</span><b>{e(r['title'])}</b><div>{e(r['text'])}</div></div>")

    h.append(f"<h2>Updates ({len(res['updates'])})</h2>")
    if res["updates"]:
        h.append("<div class='tablewrap'><table><thead><tr><th>Stufe</th><th>App</th><th>Version</th><th>Letztes Update</th><th>Hinweis</th><th>Play Store oeffnen</th></tr></thead><tbody>")
        for u in res["updates"]:
            h.append(f"<tr><td><span class='badge {u['level']}'>{e(u['level'])}</span></td><td>{e(u['label'] or u['package'])}<br><code>{e(u['package'])}</code></td>"
                     f"<td>{e(u['versionName'])}</td><td>{e((u['lastUpdate'] or '')[:10]).replace(FACTORY_DATE, 'Werk')}</td><td>{e(u['reason'])}</td>"
                     f"<td><code>python tvtool.py store \"{e(tv['name'])}\" {e(u['package'])}</code></td></tr>")
        h.append("</tbody></table></div>")
        h.append("<p class='muted'>Hinweis: Ob im Play Store eine neuere Version wartet, laesst sich per ADB nicht abfragen. "
                 "Die Liste zeigt Apps, die auf Werksstand sind oder lange kein Update bekommen haben.</p>")
    else:
        h.append("<p class='muted'>Keine Auffaelligkeiten.</p>")

    if res["changes"]:
        h.append(f"<h2>Aenderungen seit {e(res['previous_time'].replace('T', ' '))}</h2><div class='tablewrap'><table><tbody>")
        for kind, n, info in res["changes"]:
            h.append(f"<tr><td>{e(kind)}</td><td><code>{e(n)}</code></td><td>{e(info)}</td></tr>")
        h.append("</tbody></table></div>")

    if res["heavy"]:
        h.append("<h2>Groesste Speicherverbraucher (RAM, gerade jetzt)</h2><div class='tablewrap'><table><tbody>")
        for pr in res["heavy"]:
            h.append(f"<tr><td><code>{e(pr['process'])}</code></td><td>{human(pr['bytes'])}</td></tr>")
        h.append("</tbody></table></div>")

    h.append(f"<h2>Alle Apps ({len(res['apps'])})</h2><div class='filters'>"
             "<button class='on' data-cat='all'>Alle</button><button data-cat='user'>Selbst installiert</button>"
             + "".join(f"<button data-cat='{k}'>{e(v)}</button>" for k, v in CAT_LABEL.items())
             + "<input id='q' placeholder='Suchen...'></div>")
    h.append("<div class='tablewrap'><table id='apps'><thead><tr><th>App</th><th>Einstufung</th><th>Version</th><th>Aktualisiert</th><th>Groesse</th><th>Quelle</th><th>Hinweis</th></tr></thead><tbody>")
    for a in res["apps"]:
        src = "System" + (" (aktualisiert)" if a["updatedSystem"] else "") if a["system"] else ("Play Store" if a["installer"] == "com.android.vending" else (a["installer"] or "manuell (APK)"))
        state = "" if a["installed"] and not a["disabled"] else (" &middot; <b>deaktiviert</b>" if a["installed"] else " &middot; <b>entfernt (Nutzer)</b>")
        h.append(f"<tr class='{'' if a['installed'] and not a['disabled'] else 'off'}' data-cat='{a['category']}' data-user='{0 if a['system'] else 1}'>"
                 f"<td>{e(a['label'] or a['package'])}{state}<br><code>{e(a['package'])}</code></td>"
                 f"<td><span class='badge {a['category']}'>{e(CAT_LABEL[a['category']])}</span></td><td>{e(a['versionName'])}</td>"
                 f"<td>{e((a['lastUpdate'] or '')[:10]).replace(FACTORY_DATE, 'Werk')}</td><td>{human(a['size']) if a['size'] else ''}</td>"
                 f"<td>{e(src)}</td><td>{e(a['note'])}</td></tr>")
    h.append(f"</tbody></table></div><script>{JS}</script></main></body></html>")
    return "\n".join(h)


# --------------------------------------------------------------- shared API
def slug(tv: dict) -> str:
    return re.sub(r"\W+", "_", tv["name"]).strip("_")


def snapshots_for(tv: dict) -> list[Path]:
    return sorted(SNAPSHOTS.glob(f"{slug(tv)}_*.json"))


def load_latest(tv: dict) -> tuple[dict, dict] | None:
    """Letzten gespeicherten Scan laden und (mit Vergleich zum vorletzten) auswerten."""
    snaps = snapshots_for(tv)
    if not snaps:
        return None
    data = load_json(snaps[-1], None)
    previous = load_json(snaps[-2], None) if len(snaps) > 1 else None
    return data, analyse(data, load_json(KNOWLEDGE_FILE, {}), previous)


def scan_tv(exe: str, tv: dict) -> tuple[dict, dict]:
    """TV einlesen, Snapshot speichern, Auswertung zurueckgeben. Wirft RuntimeError bei Verbindungsproblem."""
    adb = Adb(exe, tv)
    ok, msg = adb.connect()
    if not ok:
        raise RuntimeError(msg)
    data = collect(adb)
    snaps = snapshots_for(tv)
    previous = load_json(snaps[-1], None) if snaps else None
    res = analyse(data, load_json(KNOWLEDGE_FILE, {}), previous)
    save_json(SNAPSHOTS / f"{slug(tv)}_{dt.datetime.now():%Y-%m-%d_%H%M%S}.json", data)
    return data, res


def log_action(tv_name: str, action: str, detail: str, result: str) -> None:
    with (BASE / "actions.log").open("a", encoding="utf-8") as f:
        f.write(f"{dt.datetime.now().isoformat(timespec='seconds')}\t{tv_name}\t{action}\t{detail}\t{result.strip()}\n")


def read_log(tv_name: str | None = None, limit: int = 200) -> list[dict]:
    path = BASE / "actions.log"
    if not path.exists():
        return []
    rows = []
    for line in path.read_text(encoding="utf-8").splitlines():
        parts = line.split("\t")
        if len(parts) >= 4 and (tv_name is None or parts[1] == tv_name):
            rows.append({"time": parts[0], "tv": parts[1], "action": parts[2], "detail": parts[3],
                         "result": parts[4] if len(parts) > 4 else ""})
    return rows[-limit:][::-1]


# ------------------------------------------------------------------ commands
def cmd_list(cfg):
    if not cfg["tvs"]:
        print("Noch keine TVs. Hinzufuegen: python tvtool.py add NAME IP")
    exe = find_adb(cfg)
    for tv in cfg["tvs"]:
        ok, msg = Adb(exe, tv).connect()
        print(f"  {tv['name']:<20} {serial(tv):<22} {msg}")


def cmd_add(cfg, name, host):
    cfg["tvs"] = [t for t in cfg["tvs"] if t["name"].lower() != name.lower()] + [{"name": name, "host": host}]
    save_json(DEVICES_FILE, cfg)
    print(f"'{name}' ({host}) gespeichert.")


def cmd_scan(cfg, names, open_report=True):
    exe = find_adb(cfg)
    kb = load_json(KNOWLEDGE_FILE, {})
    targets = cfg["tvs"] if names in (["--all"], []) else [get_tv(cfg, n) for n in names]
    for tv in targets:
        print(f"[{tv['name']}] lese Daten von {serial(tv)} (dauert ca. 20-60 Sekunden) ...")
        try:
            data, res = scan_tv(exe, tv)
        except RuntimeError as err:
            print(f"[{tv['name']}] {err}")
            continue
        REPORTS.mkdir(exist_ok=True)
        out = REPORTS / f"{slug(tv)}_{dt.datetime.now():%Y-%m-%d_%H%M}.html"
        out.write_text(render(tv, data, res), encoding="utf-8")
        print(f"[{tv['name']}] {len(res['recs'])} Empfehlungen, {len(res['updates'])} Update-Hinweise")
        for r in res["recs"]:
            print(f"   - [{r['level']}] {r['title']}")
        print(f"[{tv['name']}] Bericht: {out}")
        if open_report:
            webbrowser.open(out.as_uri())


def cmd_store(cfg, name, pkg):
    adb = Adb(find_adb(cfg), get_tv(cfg, name))
    ok, msg = adb.connect()
    if not ok:
        sys.exit(msg)
    print(adb.shell(f"am start -a android.intent.action.VIEW -d 'market://details?id={pkg}' com.android.vending").strip())
    print("Play-Store-Seite ist jetzt auf dem TV geoeffnet.")


def confirm(q: str) -> bool:
    return input(f"{q} [j/N] ").strip().lower() in ("j", "ja", "y", "yes")


def cmd_remove(cfg, name, pkg):
    kb = load_json(KNOWLEDGE_FILE, {}).get("apps", {})
    cat = kb.get(pkg, {}).get("category", "unknown")
    if cat == "keep":
        sys.exit(f"{pkg} ist als Systemkern eingestuft und wird nicht entfernt.")
    adb = Adb(find_adb(cfg), get_tv(cfg, name))
    ok, msg = adb.connect()
    if not ok:
        sys.exit(msg)
    if not confirm(f"{pkg} ({CAT_LABEL[cat]}) auf '{name}' fuer den Nutzer entfernen? (rueckgaengig mit 'restore')"):
        return
    out = adb.shell(f"pm uninstall -k --user 0 {pkg}").strip()
    print(out)
    log_action(name, "remove", pkg, out)


def cmd_restore(cfg, name, pkg):
    adb = Adb(find_adb(cfg), get_tv(cfg, name))
    ok, msg = adb.connect()
    if not ok:
        sys.exit(msg)
    out = adb.shell(f"cmd package install-existing {pkg}").strip()
    print(out)
    log_action(name, "restore", pkg, out)


def menu(cfg):
    while True:
        print("\n=== TV-Tool ===")
        for i, tv in enumerate(cfg["tvs"], 1):
            print(f"  {i}) {tv['name']} ({tv['host']}) analysieren")
        print("  a) alle TVs analysieren\n  s) Verbindungsstatus\n  n) neuen TV hinzufuegen\n  q) beenden")
        c = input("> ").strip().lower()
        if c == "q":
            return
        if c == "a":
            cmd_scan(cfg, ["--all"])
        elif c == "s":
            cmd_list(cfg)
        elif c == "n":
            cmd_add(cfg, input("Name: ").strip(), input("IP-Adresse: ").strip())
        elif c.isdigit() and 1 <= int(c) <= len(cfg["tvs"]):
            cmd_scan(cfg, [cfg["tvs"][int(c) - 1]["name"]])


def main(argv):
    cfg = load_devices()
    if not argv:
        return menu(cfg)
    cmd, args = argv[0], argv[1:]
    try:
        if cmd == "list":
            cmd_list(cfg)
        elif cmd == "add" and len(args) == 2:
            cmd_add(cfg, *args)
        elif cmd == "scan":
            no_open = "--no-open" in args
            cmd_scan(cfg, [a for a in args if a != "--no-open"], open_report=not no_open)
        elif cmd in ("store", "remove", "restore") and len(args) == 2:
            {"store": cmd_store, "remove": cmd_remove, "restore": cmd_restore}[cmd](cfg, *args)
        else:
            print(__doc__)
    except subprocess.TimeoutExpired:
        sys.exit("Zeitueberschreitung bei der Verbindung zum TV.")
    except AdbMissing as err:
        sys.exit(str(err))


if __name__ == "__main__":
    main(sys.argv[1:])
