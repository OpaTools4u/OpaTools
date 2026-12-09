"""TV-Tool App: lokale Oberflaeche zum Verwalten mehrerer Android-TVs.

Start: Doppelklick auf "TV-Tool.pyw" (oder python app.py).
Die Oberflaeche laeuft in einem eigenen Edge-App-Fenster; schliesst man es, beendet sich das Tool.
"""
from __future__ import annotations

import json
import os
import socket
import subprocess
import sys
import threading
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, quote, urlparse

import fdroid
import nextcloud as nc
import setup_tools
import tvtool as core

VERSION = "1.0"
PORT = 8765
MANUAL = core.BASE / "TV-Tool Anleitung.pdf"
LICENSE = core.BASE / "LIZENZ.txt"
UI_FILE = core.BASE / "ui.html"
AUTO_RESCAN_MIN = 15  # beim Auswaehlen automatisch neu einlesen, wenn der letzte Scan aelter ist
EDGE_PATHS = [
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
]

lock = threading.Lock()
state: dict[str, dict] = {}  # TV-Name -> {status, msg, scanning, error, checked}
last_ping = time.time()


def cfg() -> dict:
    return core.load_devices()


def adb_exe() -> str:
    return core.find_adb(cfg())


def tv_state(name: str) -> dict:
    with lock:
        return state.setdefault(name, {"status": "unknown", "msg": "wird geprueft ...", "scanning": False, "error": None})


def check_status(tv: dict) -> None:
    st = tv_state(tv["name"])
    try:
        ok, msg = core.Adb(adb_exe(), tv).connect()
        status = "online" if ok else ("unauthorized" if "autorisiert" in msg else "offline")
    except Exception as err:  # noqa: BLE001
        status, msg = "offline", str(err)
    with lock:
        st.update(status=status, msg=msg, checked=time.time())


def status_loop() -> None:
    while True:
        for tv in cfg()["tvs"]:
            if not tv_state(tv["name"])["scanning"]:
                threading.Thread(target=check_status, args=(tv,), daemon=True).start()
        time.sleep(60)


def start_scan(tv: dict) -> bool:
    st = tv_state(tv["name"])
    with lock:
        if st["scanning"]:
            return False
        st.update(scanning=True, error=None)

    def run():
        try:
            core.scan_tv(adb_exe(), tv)
            with lock:
                st.update(status="online", msg="verbunden")
        except Exception as err:  # noqa: BLE001
            with lock:
                st["error"] = str(err)
        finally:
            with lock:
                st["scanning"] = False

    threading.Thread(target=run, daemon=True).start()
    return True


def last_scan_time(tv: dict) -> str | None:
    snaps = core.snapshots_for(tv)
    if not snaps:
        return None
    data = core.load_json(snaps[-1], {})
    return data.get("time")


# ------------------------------------------------------------------- actions
def do_action(tv: dict, body: dict) -> dict:
    action, pkg = body.get("action"), (body.get("pkg") or "").strip()
    if pkg and not all(c.isalnum() or c in "._" for c in pkg):
        return {"ok": False, "msg": "Ungueltiger Paketname"}
    adb = core.Adb(adb_exe(), tv)
    ok, msg = adb.connect()
    if not ok:
        return {"ok": False, "msg": msg}
    kb = core.load_json(core.KNOWLEDGE_FILE, {}).get("apps", {})

    if action == "store":
        out = adb.shell(f"am start -a android.intent.action.VIEW -d 'market://details?id={pkg}' com.android.vending")
        ok = "Error" not in out
        return {"ok": ok, "msg": "Play-Store-Seite ist auf dem TV geoeffnet." if ok else out.strip()}

    if action == "remove":
        snap = core.load_latest(tv)
        app = next((a for a in snap[1]["apps"] if a["package"] == pkg), None) if snap else None
        if (app and app["category"] == "keep") or kb.get(pkg, {}).get("category") == "keep":
            return {"ok": False, "msg": "Diese App ist als Systemkern eingestuft und wird nicht entfernt."}
        out = adb.shell(f"pm uninstall -k --user 0 {pkg}").strip()
        core.log_action(tv["name"], "entfernt", pkg, out)
        ok = "Success" in out
        if ok:
            start_scan(tv)
        return {"ok": ok, "msg": f"{pkg} entfernt (wiederherstellbar)." if ok else out}

    if action == "restore":
        out = adb.shell(f"cmd package install-existing {pkg}").strip()
        core.log_action(tv["name"], "wiederhergestellt", pkg, out)
        ok = "installed" in out.lower() and "fail" not in out.lower()
        if ok:
            start_scan(tv)
        return {"ok": ok, "msg": f"{pkg} wiederhergestellt." if ok else out}

    if action == "anim":
        value = str(body.get("value", "0.5"))
        if value not in ("0", "0.5", "1", "1.0"):
            return {"ok": False, "msg": "Ungueltiger Wert"}
        for key in ("window_animation_scale", "transition_animation_scale", "animator_duration_scale"):
            adb.shell(f"settings put global {key} {value}")
        core.log_action(tv["name"], "animationen", value, "ok")
        start_scan(tv)
        return {"ok": True, "msg": f"Animationen auf {value}x gestellt."}

    if action == "mirror":
        return start_mirror(tv)

    if action == "storesearch":
        term = (body.get("query") or "").strip()
        if not term:
            return {"ok": False, "msg": "Suchbegriff fehlt"}
        target = f"market://details?id={term}" if "." in term and " " not in term else f"market://search?q={quote(term)}"
        out = adb.shell(f"am start -a android.intent.action.VIEW -d '{target}' com.android.vending")
        ok = "Error" not in out
        return {"ok": ok, "msg": "Play Store ist auf dem TV geoeffnet. Dort mit der Fernbedienung auf „Installieren“ druecken." if ok else out.strip()}

    return {"ok": False, "msg": f"Unbekannte Aktion: {action}"}


# ------------------------------------------------------------ Bildschirm
mirrors: dict[str, subprocess.Popen] = {}


def start_mirror(tv: dict) -> dict:
    """TV-Bildschirm mit scrcpy in einem Fenster zeigen und per Maus/Tastatur steuern."""
    SCRCPY = setup_tools.find_scrcpy()
    if not SCRCPY:
        return {"ok": False, "needScrcpy": True, "msg": "Fuer die Bildschirmsteuerung wird scrcpy benoetigt."}
    running = mirrors.get(tv["name"])
    if running and running.poll() is None:
        return {"ok": True, "msg": "Das Fenster fuer diesen TV ist schon offen."}
    sdk, _, _ = tv_caps(tv)
    args = [str(SCRCPY), "-s", core.serial(tv), f"--window-title=TV: {tv['name']}", "--max-size=1600"]
    if sdk < 30:
        args.append("--no-audio")  # Ton-Weiterleitung gibt es erst ab Android 11
    env = dict(os.environ, ADB=adb_exe())  # dieselbe adb-Version wie das Tool, sonst beenden sich die Server gegenseitig
    log = core.BASE / "cache" / "scrcpy.log"
    log.parent.mkdir(exist_ok=True)
    fh = log.open("w", encoding="utf-8")
    proc = subprocess.Popen(args, env=env, stdout=fh, stderr=subprocess.STDOUT, cwd=SCRCPY.parent,
                            creationflags=core.NO_WINDOW)
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        mirrors[tv["name"]] = proc
        core.log_action(tv["name"], "bildschirm", "scrcpy", "gestartet")
        return {"ok": True, "msg": "Bildschirm-Fenster ist offen. Klicken = Auswaehlen, Esc = Zurueck, Pfeiltasten = Navigation."}
    fh.close()
    out = log.read_text(encoding="utf-8", errors="replace").strip().splitlines()
    err = next((l for l in reversed(out) if "ERROR" in l), out[-1] if out else "unbekannter Fehler")
    return {"ok": False, "msg": f"scrcpy konnte nicht starten: {err}"}


# --------------------------------------------------------------- Nextcloud
def nc_config(path: str, b: dict) -> dict:
    cfg = nc.load()
    accs = cfg["accounts"]
    acc = next((a for a in accs if a["id"] == b.get("id")), None)
    try:
        if path == "/api/nc/account":  # anlegen oder aendern, Anmeldung wird geprueft
            url, user, pw = (b.get("url") or "").strip(), (b.get("user") or "").strip(), b.get("password") or ""
            if not url or not user:
                return {"ok": False, "msg": "Adresse und Benutzer angeben."}
            if not pw and not (acc and acc.get("password")):
                return {"ok": False, "msg": "App-Passwort angeben."}
            enc = nc.encrypt(pw) if pw else acc["password"]
            user_id = nc.check_login(url, user, nc.decrypt(enc))
            if acc is None:
                acc = {"id": str(int(time.time() * 1000)), "folders": []}
                accs.append(acc)
            acc.update(url=nc.base_url(url), user=user, userId=user_id, password=enc)
            nc.save(cfg)
            return {"ok": True, "msg": f"Anmeldung als „{user_id}“ erfolgreich.", "id": acc["id"]}
        if not acc:
            return {"ok": False, "msg": "Konto nicht gefunden"}
        if path == "/api/nc/delete":
            cfg["accounts"] = [a for a in accs if a["id"] != acc["id"]]
            nc.save(cfg)
            return {"ok": True, "msg": "Konto entfernt (auf den TVs bleibt es bis zum naechsten Einrichten)."}
        if path == "/api/nc/folders/set":  # Ordnerauswahl speichern
            folders = []
            for f in b.get("folders", []):
                if f.get("type") in nc.TYPES and f.get("name", "").strip():
                    folders.append({"path": f.get("path", "").strip("/"), "name": f["name"].strip(), "type": f["type"]})
            acc["folders"] = folders
            nc.save(cfg)
            return {"ok": True, "msg": f"{len(folders)} Ordner gespeichert."}
    except RuntimeError as err:
        return {"ok": False, "msg": str(err)}
    return {"ok": False, "msg": "Unbekannte Anfrage"}


# ------------------------------------------------------------- installation
jobs: dict[str, dict] = {}

INSTALL_ERRORS = {
    "INSTALL_FAILED_UPDATE_INCOMPATIBLE": "Die App ist schon installiert, aber aus einer anderen Quelle (andere Signatur, z. B. Play Store). "
                                          "Erst die vorhandene App deinstallieren oder beim Play Store bleiben.",
    "INSTALL_FAILED_VERSION_DOWNGRADE": "Auf dem TV ist bereits eine neuere Version installiert.",
    "INSTALL_FAILED_NO_MATCHING_ABIS": "Die App passt nicht zum Prozessor des TVs.",
    "INSTALL_FAILED_OLDER_SDK": "Die App braucht eine neuere Android-Version als die des TVs.",
    "INSTALL_FAILED_INSUFFICIENT_STORAGE": "Nicht genug Speicher auf dem TV.",
    "INSTALL_FAILED_VERIFICATION_FAILURE": "Play Protect hat die Installation abgelehnt.",
    "INSTALL_PARSE_FAILED": "Die Datei ist keine gueltige APK.",
}


def new_job(tv_name: str, title: str) -> dict:
    job_id = f"{int(time.time() * 1000)}"
    jobs[job_id] = {"id": job_id, "tv": tv_name, "title": title, "state": "running", "msg": "Startet ...", "progress": None}
    return jobs[job_id]


def install_apk(tv: dict, job: dict, apk: Path, label: str) -> None:
    job.update(msg="Installiere auf dem TV ... (bitte ggf. am TV bestaetigen)", progress=None)
    adb = core.Adb(adb_exe(), tv)
    ok, msg = adb.connect()
    if not ok:
        raise RuntimeError(msg)
    out = adb.install(str(apk))
    core.log_action(tv["name"], "installiert", label, out.splitlines()[-1] if out else "")
    if "Success" not in out:
        reason = next((txt for key, txt in INSTALL_ERRORS.items() if key in out), out[-300:])
        raise RuntimeError(reason)
    job.update(state="done", msg=f"{label} wurde installiert.")
    start_scan(tv)


def run_job(job: dict, fn) -> None:
    def wrapper():
        try:
            fn()
            if job["state"] == "running":
                job["state"] = "done"
        except Exception as err:  # noqa: BLE001
            job.update(state="error", msg=str(err))
    threading.Thread(target=wrapper, daemon=True).start()


def tv_caps(tv: dict) -> tuple[int, list[str], dict]:
    """SDK-Version, ABIs und installierte Pakete aus dem letzten Scan."""
    snaps = core.snapshots_for(tv)
    if not snaps:
        return 99, [], {}
    data = core.load_json(snaps[-1], {})
    p = data.get("props", {})
    sdk = int(p.get("ro.build.version.sdk") or 99)
    abis = [a for a in (p.get("ro.product.cpu.abilist") or "").split(",") if a]
    return sdk, abis, data.get("packages", {})


# -------------------------------------------------------------------- server
class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):  # ruhig bleiben
        pass

    def send(self, obj, code=200, ctype="application/json"):
        body = obj if isinstance(obj, bytes) else json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", f"{ctype}; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def body(self) -> dict:
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"{}")

    def find_tv(self, name):
        for tv in cfg()["tvs"]:
            if tv["name"] == name:
                return tv
        self.send({"ok": False, "msg": "TV nicht gefunden"}, 404)
        return None

    def do_GET(self):
        try:
            self._get()
        except Exception as err:  # noqa: BLE001
            self.send({"ok": False, "msg": str(err)}, 500)

    def do_POST(self):
        try:
            self._post()
        except Exception as err:  # noqa: BLE001
            self.send({"ok": False, "msg": str(err)}, 500)

    def _get(self):
        global last_ping
        last_ping = time.time()
        u = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        if u.path in ("/", "/index.html"):
            return self.send(UI_FILE.read_bytes(), ctype="text/html")
        if u.path in ("/anleitung.pdf", "/lizenz.txt"):
            f = MANUAL if u.path.endswith(".pdf") else LICENSE
            if not f.exists():
                return self.send({"ok": False, "msg": "Datei fehlt"}, 404)
            return self.send(f.read_bytes(), ctype="application/pdf" if f.suffix == ".pdf" else "text/plain")
        if u.path == "/api/setup":
            try:
                adb = core.find_adb(cfg())
            except core.AdbMissing:
                adb = None
            return self.send({"version": VERSION, "adb": adb, "scrcpy": str(setup_tools.find_scrcpy() or "") or None,
                              "status": setup_tools.status})
        if u.path == "/api/state":
            tvs = []
            for tv in cfg()["tvs"]:
                st = dict(tv_state(tv["name"]))
                tvs.append({**tv, **st, "lastScan": last_scan_time(tv)})
            return self.send({"tvs": tvs, "autoRescanMin": AUTO_RESCAN_MIN})
        if u.path == "/api/tv":
            tv = self.find_tv(q.get("name"))
            if not tv:
                return
            loaded = core.load_latest(tv)
            if not loaded:
                return self.send({"ok": True, "empty": True})
            data, res = loaded
            slim = {k: data[k] for k in ("time", "props", "mem", "uptime_s", "settings")}
            slim["disk"] = {k: v for k, v in data["disk"].items() if k != "apps"}
            return self.send({"ok": True, "data": slim, "res": res})
        if u.path == "/api/log":
            return self.send(core.read_log(q.get("name")))
        if u.path == "/api/fdroid/status":
            fdroid.ensure_loaded()
            return self.send(fdroid.status)
        if u.path == "/api/fdroid/search":
            fdroid.ensure_loaded()
            tv = self.find_tv(q.get("name"))
            if not tv:
                return
            sdk, abis, pkgs = tv_caps(tv)
            hits = fdroid.search(q.get("q", ""), sdk, abis)
            for h in hits:
                p = pkgs.get(h["package"])
                h["installed"] = ({"versionName": p["versionName"], "versionCode": p["versionCode"],
                                   "installer": p["installer"]} if p and p.get("installed") else None)
            return self.send({"status": fdroid.status, "sdk": sdk, "abis": abis, "hits": hits})
        if u.path == "/api/nc":
            return self.send(nc.public(nc.load()))
        if u.path == "/api/nc/folders":
            acc = next((a for a in nc.load()["accounts"] if a["id"] == q.get("id")), None)
            if not acc:
                return self.send({"ok": False, "msg": "Konto nicht gefunden"}, 404)
            try:
                return self.send({"ok": True, "folders": nc.list_folders(acc, q.get("path", ""))})
            except Exception as err:  # noqa: BLE001
                return self.send({"ok": False, "msg": f"Ordner konnten nicht gelesen werden: {err}"})
        if u.path == "/api/jobs":
            return self.send(sorted(jobs.values(), key=lambda j: j["id"], reverse=True)[:10])
        self.send({"ok": False}, 404)

    def upload(self, q: dict):
        tv = self.find_tv(q.get("name"))
        if not tv:
            return
        fname = Path(q.get("filename") or "upload.apk").name
        if not fname.lower().endswith(".apk"):
            return self.send({"ok": False, "msg": "Bitte eine .apk-Datei waehlen."}, 400)
        n = int(self.headers.get("Content-Length") or 0)
        dest = fdroid.DOWNLOADS / "eigene" / fname
        dest.parent.mkdir(parents=True, exist_ok=True)
        with dest.open("wb") as f:
            remaining = n
            while remaining > 0:
                chunk = self.rfile.read(min(1 << 20, remaining))
                if not chunk:
                    break
                f.write(chunk)
                remaining -= len(chunk)
        job = new_job(tv["name"], fname)
        run_job(job, lambda: install_apk(tv, job, dest, fname))
        return self.send({"ok": True, "job": job["id"]})

    def _post(self):
        global last_ping
        last_ping = time.time()
        u = urlparse(self.path)
        if u.path == "/api/install/upload":
            return self.upload({k: v[0] for k, v in parse_qs(u.query).items()})
        b = self.body()
        if u.path == "/api/setup/install":
            what = b.get("what")
            fn = {"adb": setup_tools.install_adb, "scrcpy": setup_tools.install_scrcpy}.get(what)
            if not fn:
                return self.send({"ok": False, "msg": "Unbekannt"}, 400)

            def work():
                try:
                    fn()
                    if what == "adb":
                        for tv in cfg()["tvs"]:
                            threading.Thread(target=check_status, args=(tv,), daemon=True).start()
                except Exception:  # noqa: BLE001 - Status enthaelt die Meldung
                    pass
            threading.Thread(target=work, daemon=True).start()
            return self.send({"ok": True})
        if u.path == "/api/fdroid/refresh":
            threading.Thread(target=fdroid.refresh, kwargs={"force": True}, daemon=True).start()
            return self.send({"ok": True})
        if u.path == "/api/ping":
            return self.send({"ok": True})
        if u.path.startswith("/api/nc/") and u.path not in ("/api/nc/apply", "/api/nc/restore", "/api/nc/startkodi"):
            return self.send(nc_config(u.path, b))
        if u.path == "/api/tvs/add":
            name, host = (b.get("name") or "").strip(), (b.get("host") or "").strip()
            if not name or not host:
                return self.send({"ok": False, "msg": "Name und IP angeben"}, 400)
            c = cfg()
            if any(t["name"].lower() == name.lower() for t in c["tvs"]):
                return self.send({"ok": False, "msg": "Name schon vergeben"}, 400)
            c["tvs"].append({"name": name, "host": host})
            core.save_json(core.DEVICES_FILE, c)
            threading.Thread(target=check_status, args=(c["tvs"][-1],), daemon=True).start()
            return self.send({"ok": True})
        if u.path == "/api/tvs/edit":
            c = cfg()
            for t in c["tvs"]:
                if t["name"] == b.get("name"):
                    t["host"] = (b.get("host") or t["host"]).strip()
                    core.save_json(core.DEVICES_FILE, c)
                    threading.Thread(target=check_status, args=(t,), daemon=True).start()
                    return self.send({"ok": True})
            return self.send({"ok": False, "msg": "TV nicht gefunden"}, 404)
        if u.path == "/api/tvs/delete":
            c = cfg()
            c["tvs"] = [t for t in c["tvs"] if t["name"] != b.get("name")]
            core.save_json(core.DEVICES_FILE, c)
            with lock:
                state.pop(b.get("name"), None)
            return self.send({"ok": True})
        tv = self.find_tv(b.get("name"))
        if not tv:
            return
        if u.path == "/api/check":
            check_status(tv)
            return self.send({"ok": True, **tv_state(tv["name"])})
        if u.path == "/api/scan":
            return self.send({"ok": True, "started": start_scan(tv)})
        if u.path == "/api/action":
            return self.send(do_action(tv, b))
        if u.path == "/api/nc/apply":
            job = new_job(tv["name"], "Nextcloud in Kodi einrichten")

            def work():
                res = nc.apply_to_tv(adb_exe(), tv, progress=lambda m: job.update(msg=m))
                if b.get("start"):
                    nc.start_kodi(adb_exe(), tv)
                job.update(state="done", msg=f"Fertig: {len(res['added'])} Ordner eingerichtet"
                           + (f", {len(res['removed'])} alte Eintraege ersetzt" if res["removed"] else "")
                           + (". Kodi wurde gestartet." if b.get("start") else "."), result=res)
            run_job(job, work)
            return self.send({"ok": True, "job": job["id"]})
        if u.path == "/api/nc/restore":
            try:
                stamp = nc.restore_backup(adb_exe(), tv)
                return self.send({"ok": True, "msg": f"Kodi-Quellen vom {stamp} wiederhergestellt."})
            except Exception as err:  # noqa: BLE001
                return self.send({"ok": False, "msg": str(err)})
        if u.path == "/api/nc/startkodi":
            nc.start_kodi(adb_exe(), tv)
            return self.send({"ok": True, "msg": "Kodi wird auf dem TV gestartet."})
        if u.path == "/api/install/fdroid":
            app = fdroid.lookup(b.get("pkg", ""))
            if not app:
                return self.send({"ok": False, "msg": "App nicht im F-Droid-Katalog"}, 404)
            sdk, abis, _ = tv_caps(tv)
            v = fdroid.best_version(app, sdk, abis) if abis else app["versions"][0]
            if not v:
                return self.send({"ok": False, "msg": "Keine Version dieser App passt zu diesem TV."})
            label = f"{app['name']} {v['vn']}"
            job = new_job(tv["name"], label)

            def work():
                job["msg"] = "Lade APK herunter ..."
                apk = fdroid.download(v, progress=lambda f: job.update(progress=f, msg=f"Lade APK herunter ... {f:.0%}"))
                install_apk(tv, job, apk, label)
            run_job(job, work)
            return self.send({"ok": True, "job": job["id"]})
        self.send({"ok": False}, 404)


def port_in_use() -> bool:
    with socket.socket() as s:
        return s.connect_ex(("127.0.0.1", PORT)) == 0


def open_window(url: str) -> subprocess.Popen | None:
    edge = next((p for p in EDGE_PATHS if Path(p).exists()), None)
    if edge:
        profile = core.BASE / ".app-profile"
        return subprocess.Popen([edge, f"--app={url}", f"--user-data-dir={profile}", "--window-size=1320,900",
                                 "--no-first-run", "--no-default-browser-check"])
    webbrowser.open(url)
    return None


def main():
    url = f"http://127.0.0.1:{PORT}/"
    if port_in_use():  # laeuft schon: nur Fenster oeffnen
        open_window(url)
        return
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    threading.Thread(target=status_loop, daemon=True).start()
    if "--no-window" in sys.argv:
        print(f"TV-Tool laeuft auf {url}")
        server_thread_wait()
        return
    proc = open_window(url)
    started = time.time()
    if proc:
        proc.wait()  # eigenes Edge-Profil: Prozess endet, wenn das Fenster geschlossen wird
    if not proc or time.time() - started < 15:
        # Edge hat an ein schon laufendes Fenster uebergeben: am Lebenszeichen der Oberflaeche orientieren
        server_thread_wait()
    server.shutdown()


def server_thread_wait():
    """Ohne eigenes Fenster: beenden, wenn die Oberflaeche 2 Minuten lang nichts mehr meldet."""
    while time.time() - last_ping < 120:
        time.sleep(5)


if __name__ == "__main__":
    os.chdir(core.BASE)
    main()
