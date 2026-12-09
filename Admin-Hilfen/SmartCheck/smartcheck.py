# -*- coding: utf-8 -*-
"""
SmartCheck - Android-Handy (Pixel) vom PC aus aufräumen und verwalten.

Benötigt: Python 3.8+ (mit tkinter, ist bei python.org-Installern dabei)
          ADB (Android platform-tools) - wird von start.bat automatisch geladen.
"""
import os
import queue
import re
import shutil
import subprocess
import sys
import threading
import time
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

APP_TITLE = "SmartCheck - Handy aufräumen"
HERE = os.path.dirname(os.path.abspath(__file__))

# Ordner auf dem Handy, die standardmäßig für Duplikate/Backup angeboten werden
DEFAULT_MEDIA_DIRS = ["DCIM", "Pictures", "Download", "Documents", "Movies", "Music", "Recordings"]


# ----------------------------------------------------------------------------
# Hilfsfunktionen
# ----------------------------------------------------------------------------
def human(n):
    """Bytes -> lesbare Größe."""
    try:
        n = float(n)
    except (TypeError, ValueError):
        return "?"
    for unit in ["B", "KB", "MB", "GB", "TB"]:
        if abs(n) < 1024 or unit == "TB":
            return ("%.0f %s" if unit == "B" else "%.1f %s") % (n, unit)
        n /= 1024.0


def sh_quote(s):
    """Pfad für die Handy-Shell in einfache Anführungszeichen setzen."""
    return "'" + s.replace("'", "'\\''") + "'"


def find_adb():
    exe = "adb.exe" if os.name == "nt" else "adb"
    for base in (HERE, os.path.dirname(HERE)):
        local = os.path.join(base, "platform-tools", exe)
        if os.path.isfile(local):
            return local
    return shutil.which("adb")


# ----------------------------------------------------------------------------
# ADB-Schicht
# ----------------------------------------------------------------------------
class Adb:
    def __init__(self, path):
        self.path = path
        self.serial = None

    def _run(self, args, timeout=120, use_serial=True):
        cmd = [self.path]
        if use_serial and self.serial:
            cmd += ["-s", self.serial]
        cmd += args
        kw = {}
        if os.name == "nt":
            kw["creationflags"] = 0x08000000  # CREATE_NO_WINDOW
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           timeout=timeout, **kw)
        out = p.stdout.decode("utf-8", "replace").replace("\r\n", "\n")
        err = p.stderr.decode("utf-8", "replace").replace("\r\n", "\n")
        return p.returncode, out, err

    def raw(self, *args, timeout=60):
        rc, out, err = self._run(list(args), timeout=timeout, use_serial=False)
        return (out + err).strip()

    def shell(self, command, timeout=300):
        rc, out, err = self._run(["shell", command], timeout=timeout)
        return out

    def devices(self):
        rc, out, err = self._run(["devices", "-l"], use_serial=False, timeout=20)
        devs = []
        for line in out.splitlines()[1:]:
            parts = line.split()
            if len(parts) >= 2:
                model = ""
                for p in parts[2:]:
                    if p.startswith("model:"):
                        model = p[6:].replace("_", " ")
                devs.append((parts[0], parts[1], model))
        return devs

    def pull(self, remote, local, timeout=3600):
        rc, out, err = self._run(["pull", "-a", remote, local], timeout=timeout)
        return rc == 0, (out + err).strip()


# ----------------------------------------------------------------------------
# Parser (getrennt, damit testbar)
# ----------------------------------------------------------------------------
def parse_packages(text):
    pk = set()
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("package:"):
            pk.add(line[8:].strip())
    return pk


def parse_diskstats(text):
    """dumpsys diskstats -> {pkg: (app, data, cache)} in Bytes."""
    def arr(key):
        m = re.search(key + r":\s*\[(.*?)\]", text, re.S)
        if not m:
            return []
        return [x.strip().strip('"') for x in m.group(1).split(",") if x.strip()]
    names = arr("Package Names")
    app, data, cache = arr("App Sizes"), arr("App Data Sizes"), arr("Cache Sizes")
    res = {}
    for i, n in enumerate(names):
        def g(a):
            try:
                return int(a[i])
            except (IndexError, ValueError):
                return 0
        res[n] = (g(app), g(data), g(cache))
    return res


def parse_usagestats(text):
    """dumpsys usagestats -> {pkg: 'YYYY-MM-DD HH:MM:SS'} (jeweils der späteste Wert)."""
    res = {}
    for m in re.finditer(r'package=(\S+)\s.*?lastTimeUsed="([^"]+)"', text):
        pkg, ts = m.group(1), m.group(2)
        if ts.startswith("1970"):
            continue
        if ts > res.get(pkg, ""):
            res[pkg] = ts
    return res


def parse_stat_lines(text):
    """Zeilen 'size|mtime|path' -> Liste (path, size, mtime)."""
    out = []
    for line in text.splitlines():
        parts = line.split("|", 2)
        if len(parts) == 3:
            try:
                out.append((parts[2], int(parts[0]), int(parts[1])))
            except ValueError:
                pass
    return out


def parse_df(text):
    """df -k Ausgabe -> (gesamt, belegt, frei) in Bytes für die erste Datenzeile."""
    for line in text.splitlines()[1:]:
        p = line.split()
        if len(p) >= 4:
            try:
                return int(p[1]) * 1024, int(p[2]) * 1024, int(p[3]) * 1024
            except ValueError:
                continue
    return None


# ----------------------------------------------------------------------------
# Oberfläche
# ----------------------------------------------------------------------------
class App(tk.Tk):
    def __init__(self, adb_path):
        super().__init__()
        self.title(APP_TITLE)
        self.geometry("1100x700")
        self.minsize(900, 550)
        self.adb = Adb(adb_path) if adb_path else None
        self.q = queue.Queue()
        self.busy = False
        self._devs = []

        style = ttk.Style(self)
        if "vista" in style.theme_names():
            style.theme_use("vista")

        top = ttk.Frame(self, padding=(8, 6))
        top.pack(fill="x")
        ttk.Label(top, text="Gerät:").pack(side="left")
        self.dev_var = tk.StringVar()
        self.dev_combo = ttk.Combobox(top, textvariable=self.dev_var, state="readonly", width=50)
        self.dev_combo.pack(side="left", padx=6)
        self.dev_combo.bind("<<ComboboxSelected>>", lambda e: self.select_device())
        ttk.Button(top, text="Aktualisieren", command=self.refresh_devices).pack(side="left")
        self.free_lbl = ttk.Label(top, text="")
        self.free_lbl.pack(side="right")

        self.nb = ttk.Notebook(self)
        self.nb.pack(fill="both", expand=True, padx=8)
        self._build_connect_tab()
        self._build_apps_tab()
        self._build_storage_tab()
        self._build_dupes_tab()
        self._build_cache_tab()
        self._build_backup_tab()

        bottom = ttk.Frame(self, padding=(8, 4))
        bottom.pack(fill="x")
        self.progress = ttk.Progressbar(bottom, mode="indeterminate", length=180)
        self.progress.pack(side="right")
        self.status = tk.StringVar(value="Bereit.")
        ttk.Label(bottom, textvariable=self.status).pack(side="left")

        self.after(100, self._poll)
        if not self.adb:
            messagebox.showerror(APP_TITLE, "ADB wurde nicht gefunden.\n\nBitte SmartCheck über start.bat "
                                 "starten, das lädt ADB automatisch herunter.")
        else:
            self.refresh_devices()

    # ---------------- Hintergrund-Aufgaben ----------------
    def run_bg(self, label, func, done=None, determinate=False):
        if not self.adb:
            return
        if self.busy:
            messagebox.showinfo(APP_TITLE, "Es läuft gerade noch eine Aufgabe, bitte kurz warten.")
            return
        self.busy = True
        self.status.set(label + " ...")
        if determinate:
            self.progress.config(mode="determinate", value=0)
        else:
            self.progress.config(mode="indeterminate")
            self.progress.start(12)

        def worker():
            try:
                res = func()
                self.q.put(("done", done, res, label))
            except Exception as e:  # noqa
                self.q.put(("error", None, e, label))
        threading.Thread(target=worker, daemon=True).start()

    def ui(self, fn, *a):
        """Aus einem Hintergrund-Thread etwas in der Oberfläche ausführen."""
        self.q.put(("call", fn, a, None))

    def _poll(self):
        try:
            while True:
                kind, fn, payload, label = self.q.get_nowait()
                if kind == "call":
                    fn(*payload)
                    continue
                self.busy = False
                self.progress.stop()
                self.progress.config(mode="determinate", value=0)
                if kind == "error":
                    self.status.set("Fehler: %s" % payload)
                    messagebox.showerror(APP_TITLE, "%s fehlgeschlagen:\n\n%s" % (label, payload))
                else:
                    self.status.set(label + " - fertig.")
                    if fn:
                        fn(payload)
        except queue.Empty:
            pass
        self.after(100, self._poll)

    def need_device(self):
        if not self.adb or not self.adb.serial:
            messagebox.showinfo(APP_TITLE, "Kein Handy verbunden. Bitte zuerst im Reiter "
                                "'Verbindung' verbinden.")
            return False
        return True

    # ---------------- Geräte ----------------
    def refresh_devices(self):
        def job():
            return self.adb.devices()

        def done(devs):
            self._devs = devs
            labels = []
            for serial, state, model in devs:
                hint = {"unauthorized": "  (am Handy erlauben!)", "offline": "  (offline)"}.get(state, "")
                labels.append("%s  [%s]%s" % (model or "Android", serial, hint))
            self.dev_combo["values"] = labels
            ok = [i for i, d in enumerate(devs) if d[1] == "device"]
            if ok:
                self.dev_combo.current(ok[0])
                self.select_device()
            else:
                self.dev_var.set("" if not labels else labels[0])
                self.adb.serial = None
                self.free_lbl.config(text="Kein Handy verbunden")
        self.run_bg("Suche Geräte", job, done)

    def select_device(self):
        i = self.dev_combo.current()
        if i < 0 or i >= len(self._devs):
            return
        serial, state, model = self._devs[i]
        if state != "device":
            self.adb.serial = None
            messagebox.showinfo(APP_TITLE, "Das Handy ist '%s'. Bei 'unauthorized' bitte auf dem Handy "
                                "den Dialog 'USB-Debugging zulassen' bestätigen und dann "
                                "'Aktualisieren' klicken." % state)
            return
        self.adb.serial = serial
        self.update_free()

    def update_free(self):
        if not self.adb or not self.adb.serial:
            return

        def job():
            return parse_df(self.adb.shell("df -k /data"))

        def done(r):
            if r:
                total, used, free = r
                self.free_lbl.config(text="Speicher: %s frei von %s" % (human(free), human(total)))
        threading.Thread(target=lambda: self.ui(done, job()), daemon=True).start()

    # ======================================================================
    # Reiter: Verbindung
    # ======================================================================
    def _build_connect_tab(self):
        f = ttk.Frame(self.nb, padding=12)
        self.nb.add(f, text="Verbindung")

        info = (
            "So verbindest du dein Pixel (einmalige Vorbereitung):\n"
            "  1. Einstellungen > Über das Telefon > 7x auf 'Build-Nummer' tippen (Entwickleroptionen an).\n"
            "  2. Einstellungen > System > Entwickleroptionen > 'USB-Debugging' einschalten.\n\n"
            "Variante A - Netzwerk über das LAN-Dock (empfohlen für dich):\n"
            "  a) Handy einmal kurz per USB-Kabel direkt an den PC stecken, Dialog am Handy erlauben.\n"
            "  b) Unten auf 'Netzwerk-ADB einschalten' klicken (merkt sich die IP des Handys).\n"
            "  c) Handy zurück ins Dock stecken und auf 'Verbinden' klicken.\n"
            "  Nach jedem Neustart des Handys muss Schritt a) und b) wiederholt werden.\n\n"
            "Variante B - USB: Handy per Kabel an den PC, fertig. Am schnellsten für große Backups.\n\n"
            "Variante C - WLAN: 'Debugging über WLAN' in den Entwickleroptionen (funktioniert nur im WLAN, nicht über LAN).\n"
            "  Dort 'Gerät mit Kopplungscode koppeln' wählen und IP:Port + Code unten eintragen."
        )
        ttk.Label(f, text=info, justify="left").pack(anchor="w")

        box = ttk.LabelFrame(f, text="Netzwerk (LAN/WLAN)", padding=10)
        box.pack(fill="x", pady=12)
        ttk.Button(box, text="Netzwerk-ADB einschalten (Handy per USB angesteckt)",
                   command=self.enable_tcpip).grid(row=0, column=0, columnspan=4, sticky="w", pady=(0, 8))
        ttk.Label(box, text="IP-Adresse des Handys:").grid(row=1, column=0, sticky="w")
        self.ip_var = tk.StringVar(value=self._load_setting("ip", ""))
        ttk.Entry(box, textvariable=self.ip_var, width=22).grid(row=1, column=1, padx=6)
        ttk.Label(box, text="Port:").grid(row=1, column=2)
        self.port_var = tk.StringVar(value="5555")
        ttk.Entry(box, textvariable=self.port_var, width=8).grid(row=1, column=3, padx=6)
        ttk.Button(box, text="Verbinden", command=self.connect_ip).grid(row=1, column=4, padx=6)
        ttk.Button(box, text="Trennen", command=self.disconnect_ip).grid(row=1, column=5)

        ttk.Label(box, text="WLAN-Kopplung  IP:Port:").grid(row=2, column=0, sticky="w", pady=(10, 0))
        self.pair_addr = tk.StringVar()
        ttk.Entry(box, textvariable=self.pair_addr, width=22).grid(row=2, column=1, padx=6, pady=(10, 0))
        ttk.Label(box, text="Code:").grid(row=2, column=2, pady=(10, 0))
        self.pair_code = tk.StringVar()
        ttk.Entry(box, textvariable=self.pair_code, width=8).grid(row=2, column=3, padx=6, pady=(10, 0))
        ttk.Button(box, text="Koppeln", command=self.pair).grid(row=2, column=4, padx=6, pady=(10, 0))

        self.conn_log = tk.Text(f, height=6, state="disabled")
        self.conn_log.pack(fill="both", expand=True)

    def _settings_file(self):
        return os.path.join(HERE, "smartcheck_settings.txt")

    def _load_setting(self, key, default):
        try:
            with open(self._settings_file(), encoding="utf-8") as fh:
                for line in fh:
                    k, _, v = line.strip().partition("=")
                    if k == key:
                        return v
        except OSError:
            pass
        return default

    def _save_setting(self, key, value):
        data = {}
        try:
            with open(self._settings_file(), encoding="utf-8") as fh:
                for line in fh:
                    k, _, v = line.strip().partition("=")
                    if k:
                        data[k] = v
        except OSError:
            pass
        data[key] = value
        try:
            with open(self._settings_file(), "w", encoding="utf-8") as fh:
                for k, v in data.items():
                    fh.write("%s=%s\n" % (k, v))
        except OSError:
            pass

    def log(self, text):
        self.conn_log.config(state="normal")
        self.conn_log.insert("end", text.strip() + "\n")
        self.conn_log.see("end")
        self.conn_log.config(state="disabled")

    def enable_tcpip(self):
        if not self.need_device():
            return

        def job():
            ipout = self.adb.shell("ip -f inet addr show")
            ips = []
            iface = None
            for line in ipout.splitlines():
                m = re.match(r"\d+:\s+(\S+?):", line)
                if m:
                    iface = m.group(1)
                m = re.search(r"inet (\d+\.\d+\.\d+\.\d+)", line)
                if m and not m.group(1).startswith("127.") and not (iface or "").startswith(("rmnet", "dummy", "lo")):
                    ips.append((iface, m.group(1)))
            out = self.adb.raw("-s", self.adb.serial, "tcpip", "5555")
            return ips, out

        def done(res):
            ips, out = res
            self.log(out or "Netzwerk-ADB auf Port 5555 eingeschaltet.")
            if ips:
                pref = [ip for i, ip in ips if (i or "").startswith("eth")] or [ip for i, ip in ips]
                self.ip_var.set(pref[0])
                self._save_setting("ip", pref[0])
                self.port_var.set("5555")
                self.log("Gefundene Adressen: " + ", ".join("%s (%s)" % (ip, i) for i, ip in ips))
                self.log("Jetzt Handy ins Dock stecken und auf 'Verbinden' klicken.")
            else:
                self.log("Keine Netzwerk-Adresse gefunden. Ist das Handy im Dock mit LAN verbunden? "
                         "IP ggf. im Router nachsehen und oben eintragen.")
        self.run_bg("Netzwerk-ADB einschalten", job, done)

    def connect_ip(self):
        ip, port = self.ip_var.get().strip(), self.port_var.get().strip() or "5555"
        if not ip:
            messagebox.showinfo(APP_TITLE, "Bitte die IP-Adresse des Handys eintragen.")
            return
        self._save_setting("ip", ip)

        def done(out):
            self.log(out)
            self.refresh_devices()
        self.run_bg("Verbinde mit %s:%s" % (ip, port), lambda: self.adb.raw("connect", "%s:%s" % (ip, port), timeout=20), done)

    def disconnect_ip(self):
        ip, port = self.ip_var.get().strip(), self.port_var.get().strip() or "5555"

        def done(out):
            self.log(out)
            self.refresh_devices()
        self.run_bg("Trennen", lambda: self.adb.raw("disconnect", "%s:%s" % (ip, port)), done)

    def pair(self):
        addr, code = self.pair_addr.get().strip(), self.pair_code.get().strip()
        if not addr or not code:
            messagebox.showinfo(APP_TITLE, "Bitte IP:Port und Code aus dem Kopplungsdialog am Handy eintragen.")
            return
        self.run_bg("Koppeln", lambda: self.adb.raw("pair", addr, code, timeout=30),
                    lambda out: self.log(out + "\nJetzt im Handy unter 'Debugging über WLAN' die IP-Adresse & Port "
                                         "(nicht die Kopplungs-Adresse) ablesen und oben 'Verbinden'."))

    # ======================================================================
    # Reiter: Apps
    # ======================================================================
    def _build_apps_tab(self):
        f = ttk.Frame(self.nb, padding=8)
        self.nb.add(f, text="Apps")
        bar = ttk.Frame(f)
        bar.pack(fill="x")
        ttk.Button(bar, text="Apps laden", command=self.load_apps).pack(side="left")
        ttk.Label(bar, text="  Anzeigen:").pack(side="left")
        self.app_filter = tk.StringVar(value="Eigene Apps")
        cb = ttk.Combobox(bar, textvariable=self.app_filter, state="readonly", width=20,
                          values=["Eigene Apps", "System-Apps", "Deaktivierte Apps", "Alle"])
        cb.pack(side="left", padx=4)
        cb.bind("<<ComboboxSelected>>", lambda e: self.fill_apps())
        ttk.Label(bar, text="  Suche:").pack(side="left")
        self.app_search = tk.StringVar()
        self.app_search.trace_add("write", lambda *a: self.fill_apps())
        ttk.Entry(bar, textvariable=self.app_search, width=25).pack(side="left", padx=4)

        cols = ("pkg", "typ", "app", "data", "cache", "total", "last")
        heads = ("Paketname", "Art", "App", "Daten", "Cache", "Gesamt", "Zuletzt benutzt")
        widths = (330, 90, 80, 80, 80, 90, 150)
        self.app_tree = self._make_tree(f, cols, heads, widths)

        acts = ttk.Frame(f)
        acts.pack(fill="x", pady=(6, 0))
        ttk.Button(acts, text="Deinstallieren", command=self.app_uninstall).pack(side="left")
        ttk.Button(acts, text="Deaktivieren", command=lambda: self.app_simple("disable")).pack(side="left", padx=4)
        ttk.Button(acts, text="Aktivieren / Wiederherstellen", command=lambda: self.app_simple("enable")).pack(side="left")
        ttk.Button(acts, text="App-Daten löschen", command=lambda: self.app_simple("clear")).pack(side="left", padx=4)
        ttk.Button(acts, text="Auf dem Handy öffnen (Info)", command=lambda: self.app_simple("info")).pack(side="left")
        ttk.Label(acts, text="  Strg-Klick = mehrere Apps, Spaltenkopf = sortieren",
                  foreground="gray").pack(side="left")
        self.apps = []

    def _make_tree(self, parent, cols, heads, widths, selectmode="extended"):
        wrap = ttk.Frame(parent)
        wrap.pack(fill="both", expand=True, pady=(6, 0))
        tree = ttk.Treeview(wrap, columns=cols, show="headings", selectmode=selectmode)
        vs = ttk.Scrollbar(wrap, orient="vertical", command=tree.yview)
        tree.configure(yscrollcommand=vs.set)
        tree.pack(side="left", fill="both", expand=True)
        vs.pack(side="right", fill="y")
        for c, h, w in zip(cols, heads, widths):
            tree.heading(c, text=h, command=lambda c=c, t=tree: self._sort_tree(t, c))
            tree.column(c, width=w, anchor="w" if w > 120 else "e")
        tree._sortkeys = {}
        tree._reverse = {}
        return tree

    def _sort_tree(self, tree, col):
        rev = not tree._reverse.get(col, col in ("app", "data", "cache", "total", "size", "last"))
        tree._reverse[col] = rev
        items = list(tree.get_children(""))

        def key(iid):
            k = tree._sortkeys.get((iid, col))
            return k if k is not None else tree.set(iid, col).lower()
        items.sort(key=key, reverse=rev)
        for i, iid in enumerate(items):
            tree.move(iid, "", i)

    def load_apps(self):
        if not self.need_device():
            return

        def job():
            all_p = parse_packages(self.adb.shell("pm list packages"))
            user_p = parse_packages(self.adb.shell("pm list packages -3"))
            dis_p = parse_packages(self.adb.shell("pm list packages -d"))
            # Pakete, die für den Nutzer deinstalliert wurden (noch wiederherstellbar)
            uninst = parse_packages(self.adb.shell("pm list packages -u")) - all_p
            sizes = parse_diskstats(self.adb.shell("dumpsys diskstats", timeout=120))
            usage = parse_usagestats(self.adb.shell("dumpsys usagestats", timeout=120))
            apps = []
            for p in sorted(all_p | uninst):
                if p in uninst:
                    typ = "Entfernt"
                elif p in dis_p:
                    typ = "Deaktiviert"
                elif p in user_p:
                    typ = "Eigene"
                else:
                    typ = "System"
                a, d, c = sizes.get(p, (0, 0, 0))
                apps.append({"pkg": p, "typ": typ, "app": a, "data": d, "cache": c,
                             "total": a + d + c, "last": usage.get(p, ""), "user": p in user_p})
            return apps

        def done(apps):
            self.apps = apps
            self.fill_apps()
            self.status.set("%d Apps geladen." % len(apps))
        self.run_bg("Lade App-Liste (dauert ein paar Sekunden)", job, done)

    def fill_apps(self):
        t = self.app_tree
        t.delete(*t.get_children())
        flt = self.app_filter.get()
        s = self.app_search.get().lower().strip()
        rows = []
        for a in self.apps:
            if flt == "Eigene Apps" and a["typ"] != "Eigene":
                continue
            if flt == "System-Apps" and a["typ"] != "System":
                continue
            if flt == "Deaktivierte Apps" and a["typ"] not in ("Deaktiviert", "Entfernt"):
                continue
            if s and s not in a["pkg"].lower():
                continue
            rows.append(a)
        rows.sort(key=lambda a: -a["total"])
        for a in rows:
            iid = t.insert("", "end", iid=a["pkg"], values=(
                a["pkg"], a["typ"], human(a["app"]), human(a["data"]), human(a["cache"]),
                human(a["total"]), a["last"] or "-"))
            for k in ("app", "data", "cache", "total"):
                t._sortkeys[(iid, k)] = a[k]
            t._sortkeys[(iid, "last")] = a["last"]

    def _selected_apps(self):
        sel = list(self.app_tree.selection())
        if not sel:
            messagebox.showinfo(APP_TITLE, "Bitte zuerst eine oder mehrere Apps auswählen.")
        return sel

    def _app(self, pkg):
        for a in self.apps:
            if a["pkg"] == pkg:
                return a
        return {"user": False, "typ": "?"}

    def app_uninstall(self):
        sel = self._selected_apps()
        if not sel or not self.need_device():
            return
        sys_apps = [p for p in sel if not self._app(p)["user"]]
        msg = "Diese %d App(s) deinstallieren?\n\n%s" % (len(sel), "\n".join(sel[:15]) + ("\n..." if len(sel) > 15 else ""))
        if sys_apps:
            msg += ("\n\nHinweis: %d davon sind System-Apps. Die werden nur für deinen Nutzer entfernt "
                    "und lassen sich mit 'Aktivieren / Wiederherstellen' zurückholen. Entferne keine "
                    "System-Apps, die du nicht kennst (z. B. com.android.*, com.google.android.gms)!" % len(sys_apps))
        if not messagebox.askyesno(APP_TITLE, msg, icon="warning"):
            return

        def job():
            out = []
            for p in sel:
                if self._app(p)["user"]:
                    r = self.adb.raw("-s", self.adb.serial, "uninstall", p, timeout=120)
                else:
                    r = self.adb.shell("pm uninstall -k --user 0 %s" % p)
                out.append("%s: %s" % (p, r.strip()))
            return out

        self.run_bg("Deinstalliere", job, self._after_app_action)

    def app_simple(self, action):
        sel = self._selected_apps()
        if not sel or not self.need_device():
            return
        if action == "info":
            self.run_bg("Öffne App-Info", lambda: self.adb.shell(
                "am start -a android.settings.APPLICATION_DETAILS_SETTINGS -d package:%s" % sel[0]))
            return
        if action == "clear":
            if not messagebox.askyesno(APP_TITLE, "Alle Daten von %d App(s) löschen?\n\nDie App ist danach wie neu "
                                       "installiert: Anmeldungen, Einstellungen und lokal gespeicherte Inhalte "
                                       "sind weg.\n\n%s" % (len(sel), "\n".join(sel[:15])), icon="warning"):
                return
        if action == "disable":
            if not messagebox.askyesno(APP_TITLE, "%d App(s) deaktivieren?\n(Lässt sich jederzeit wieder aktivieren.)"
                                       % len(sel)):
                return

        def job():
            out = []
            for p in sel:
                if action == "disable":
                    r = self.adb.shell("pm disable-user --user 0 %s" % p)
                elif action == "clear":
                    r = self.adb.shell("pm clear %s" % p)
                else:  # enable / wiederherstellen
                    r = ""
                    if self._app(p)["typ"] == "Entfernt":
                        r = self.adb.shell("cmd package install-existing %s" % p) + " "
                    r += self.adb.shell("pm enable %s" % p)
                out.append("%s: %s" % (p, r.strip()))
            return out
        self.run_bg("App-Aktion", job, self._after_app_action)

    def _after_app_action(self, out):
        messagebox.showinfo(APP_TITLE, "Ergebnis:\n\n" + "\n".join(out[:25]))
        self.load_apps()
        self.update_free()

    # ======================================================================
    # Reiter: Speicher
    # ======================================================================
    def _build_storage_tab(self):
        f = ttk.Frame(self.nb, padding=8)
        self.nb.add(f, text="Speicher")
        bar = ttk.Frame(f)
        bar.pack(fill="x")
        ttk.Button(bar, text="Ordner analysieren", command=self.scan_folders).pack(side="left")
        ttk.Button(bar, text="Größte Dateien suchen", command=self.scan_big).pack(side="left", padx=6)
        ttk.Label(bar, text="ab").pack(side="left")
        self.big_min = tk.StringVar(value="50")
        ttk.Spinbox(bar, from_=1, to=10000, textvariable=self.big_min, width=6).pack(side="left", padx=3)
        ttk.Label(bar, text="MB").pack(side="left")

        self.overview = ttk.Label(f, text="", justify="left")
        self.overview.pack(anchor="w", pady=(6, 0))

        cols = ("path", "size", "date")
        self.st_tree = self._make_tree(f, cols, ("Pfad auf dem Handy", "Größe", "Geändert"), (650, 100, 150))
        self.st_mode = None

        acts = ttk.Frame(f)
        acts.pack(fill="x", pady=(6, 0))
        ttk.Button(acts, text="Auf PC kopieren", command=lambda: self.copy_to_pc(self.st_tree)).pack(side="left")
        ttk.Button(acts, text="Vom Handy löschen", command=lambda: self.delete_files(self.st_tree)).pack(side="left", padx=6)
        ttk.Button(acts, text="Ordner öffnen (Unterordner analysieren)", command=self.drill).pack(side="left")
        self.st_base = "/sdcard"

    def scan_folders(self, base=None):
        if not self.need_device():
            return
        base = base or "/sdcard"
        self.st_base = base

        def job():
            df = parse_df(self.adb.shell("df -k /data"))
            # du über alle Einträge (inkl. versteckter); Fehler bei geschützten Ordnern ignorieren
            out = self.adb.shell("cd %s && du -sk -- * .[!.]* 2>/dev/null" % sh_quote(base), timeout=900)
            rows = []
            for line in out.splitlines():
                p = line.split("\t", 1) if "\t" in line else line.split(None, 1)
                if len(p) == 2:
                    try:
                        rows.append((base.rstrip("/") + "/" + p[1].strip(), int(p[0]) * 1024))
                    except ValueError:
                        pass
            return df, rows

        def done(res):
            df, rows = res
            if df:
                total, used, free = df
                self.overview.config(text="Interner Speicher: %s belegt, %s frei, %s gesamt.   "
                                     "Analysierter Ordner: %s" % (human(used), human(free), human(total), base))
            t = self.st_tree
            t.delete(*t.get_children())
            self.st_mode = "folders"
            for path, size in sorted(rows, key=lambda r: -r[1]):
                iid = t.insert("", "end", values=(path, human(size), ""))
                t._sortkeys[(iid, "size")] = size
        self.run_bg("Analysiere %s" % base, job, done)

    def drill(self):
        sel = self.st_tree.selection()
        if not sel:
            messagebox.showinfo(APP_TITLE, "Bitte einen Ordner auswählen.")
            return
        self.scan_folders(self.st_tree.set(sel[0], "path"))

    def scan_big(self):
        if not self.need_device():
            return
        try:
            mb = int(self.big_min.get())
        except ValueError:
            mb = 50

        def job():
            out = self.adb.shell("find /sdcard/ -type f -size +%dM -exec stat -c '%%s|%%Y|%%n' {} + 2>/dev/null" % mb,
                                 timeout=900)
            return parse_stat_lines(out)

        def done(rows):
            t = self.st_tree
            t.delete(*t.get_children())
            self.st_mode = "files"
            for path, size, mt in sorted(rows, key=lambda r: -r[1]):
                iid = t.insert("", "end", values=(path, human(size), time.strftime("%Y-%m-%d %H:%M", time.localtime(mt))))
                t._sortkeys[(iid, "size")] = size
                t._sortkeys[(iid, "date")] = mt
            self.overview.config(text="%d Dateien größer als %d MB, zusammen %s." %
                                 (len(rows), mb, human(sum(r[1] for r in rows))))
        self.run_bg("Suche große Dateien", job, done)

    def copy_to_pc(self, tree, paths=None):
        if not self.need_device():
            return
        paths = paths or [tree.set(i, "path") for i in tree.selection()]
        if not paths:
            messagebox.showinfo(APP_TITLE, "Bitte zuerst Dateien/Ordner auswählen.")
            return
        target = filedialog.askdirectory(title="Zielordner auf dem PC wählen")
        if not target:
            return

        def job():
            errs = []
            for p in paths:
                ok, msg = self.adb.pull(p, target)
                if not ok:
                    errs.append("%s: %s" % (p, msg))
            return errs

        def done(errs):
            if errs:
                messagebox.showwarning(APP_TITLE, "Einige Dateien konnten nicht kopiert werden:\n\n" + "\n".join(errs[:20]))
            else:
                messagebox.showinfo(APP_TITLE, "%d Element(e) nach %s kopiert." % (len(paths), target))
        self.run_bg("Kopiere auf den PC", job, done)

    def delete_files(self, tree, paths=None, after=None):
        if not self.need_device():
            return
        paths = paths or [tree.set(i, "path") for i in tree.selection()]
        if not paths:
            messagebox.showinfo(APP_TITLE, "Bitte zuerst Dateien/Ordner auswählen.")
            return
        bad = [p for p in paths if p.rstrip("/") in ("/sdcard", "/sdcard/Android", "/storage/emulated/0")]
        if bad:
            messagebox.showerror(APP_TITLE, "Diese Ordner werden aus Sicherheitsgründen nicht gelöscht:\n" + "\n".join(bad))
            return
        if not messagebox.askyesno(APP_TITLE, "%d Element(e) ENDGÜLTIG vom Handy löschen?\n\n%s\n\nDas lässt sich "
                                   "nicht rückgängig machen. Tipp: vorher 'Auf PC kopieren'." %
                                   (len(paths), "\n".join(paths[:15]) + ("\n..." if len(paths) > 15 else "")),
                                   icon="warning"):
            return

        def job():
            for p in paths:
                self.adb.shell("rm -rf -- %s" % sh_quote(p))
                # Mediendatenbank informieren, damit keine "Geister-Bilder" in der Galerie bleiben
                self.adb.shell("am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d %s >/dev/null 2>&1"
                               % sh_quote("file://" + p))
            return len(paths)

        def done(n):
            for iid in list(tree.selection()):
                if tree.set(iid, "path") in paths:
                    tree.delete(iid)
            self.update_free()
            if after:
                after(paths)
            messagebox.showinfo(APP_TITLE, "%d Element(e) gelöscht." % n)
        self.run_bg("Lösche", job, done)

    # ======================================================================
    # Reiter: Duplikate
    # ======================================================================
    def _build_dupes_tab(self):
        f = ttk.Frame(self.nb, padding=8)
        self.nb.add(f, text="Duplikate")
        ttk.Label(f, text="Durchsucht die gewählten Ordner auf dem Handy nach Dateien mit exakt gleichem Inhalt "
                  "(Prüfsumme). Pro Gruppe wird die älteste Datei behalten, die anderen sind vorausgewählt.",
                  wraplength=1000, justify="left").pack(anchor="w")
        bar = ttk.Frame(f)
        bar.pack(fill="x", pady=4)
        self.dupe_dirs = {}
        for d in DEFAULT_MEDIA_DIRS:
            v = tk.BooleanVar(value=d in ("DCIM", "Pictures", "Download"))
            self.dupe_dirs[d] = v
            ttk.Checkbutton(bar, text=d, variable=v).pack(side="left")
        ttk.Button(bar, text="Duplikate suchen", command=self.scan_dupes).pack(side="left", padx=10)

        cols = ("path", "size", "date", "keep")
        self.dp_tree = self._make_tree(f, cols, ("Datei", "Größe", "Geändert", "Aktion"), (640, 100, 150, 90))
        self.dp_tree.tag_configure("group", background="#e8eef7")
        self.dp_tree.tag_configure("del", foreground="#b00020")
        self.dp_tree.bind("<Double-1>", self.toggle_dupe)

        acts = ttk.Frame(f)
        acts.pack(fill="x", pady=(6, 0))
        ttk.Button(acts, text="Markierte Duplikate löschen", command=self.delete_dupes).pack(side="left")
        ttk.Label(acts, text="  Doppelklick auf eine Datei wechselt zwischen 'behalten' und 'löschen'.",
                  foreground="gray").pack(side="left")
        self.dupe_summary = ttk.Label(acts, text="")
        self.dupe_summary.pack(side="right")

    def scan_dupes(self):
        if not self.need_device():
            return
        dirs = [d for d, v in self.dupe_dirs.items() if v.get()]
        if not dirs:
            return

        def job():
            paths = " ".join(sh_quote("/sdcard/" + d + "/") for d in dirs)
            out = self.adb.shell("find %s -type f -size +0 -exec stat -c '%%s|%%Y|%%n' {} + 2>/dev/null" % paths,
                                 timeout=900)
            files = parse_stat_lines(out)
            by_size = {}
            for p, s, m in files:
                by_size.setdefault(s, []).append((p, s, m))
            cands = [x for grp in by_size.values() if len(grp) > 1 for x in grp]
            self.ui(self.status.set, "%d Dateien gefunden, prüfe %d Kandidaten ..." % (len(files), len(cands)))
            hashes = {}
            batch = 40
            for i in range(0, len(cands), batch):
                chunk = cands[i:i + batch]
                o = self.adb.shell("md5sum " + " ".join(sh_quote(p) for p, s, m in chunk) + " 2>/dev/null", timeout=900)
                for line in o.splitlines():
                    h, _, p = line.partition("  ")
                    if p:
                        hashes[p] = h
                self.ui(self.progress.config, {"value": 100.0 * (i + len(chunk)) / max(1, len(cands))})
            groups = {}
            for p, s, m in cands:
                h = hashes.get(p)
                if h:
                    groups.setdefault((s, h), []).append((p, s, m))
            return [sorted(g, key=lambda x: (x[2], len(x[0]))) for g in groups.values() if len(g) > 1]

        def done(groups):
            t = self.dp_tree
            t.delete(*t.get_children())
            groups.sort(key=lambda g: -g[0][1] * (len(g) - 1))
            waste = 0
            for n, g in enumerate(groups, 1):
                gid = t.insert("", "end", values=("Gruppe %d  (%d gleiche Dateien)" % (n, len(g)), human(g[0][1]), "", ""),
                               tags=("group",), open=True)
                for k, (p, s, m) in enumerate(g):
                    act = "behalten" if k == 0 else "löschen"
                    t.insert("", "end", values=(p, human(s), time.strftime("%Y-%m-%d %H:%M", time.localtime(m)), act),
                             tags=() if k == 0 else ("del",))
                waste += s * (len(g) - 1)
            self.dupe_summary.config(text="%d Gruppen, %s können frei werden." % (len(groups), human(waste)))
        self.run_bg("Suche Duplikate", job, done, determinate=True)

    def toggle_dupe(self, event):
        iid = self.dp_tree.identify_row(event.y)
        if not iid or "group" in self.dp_tree.item(iid, "tags"):
            return
        cur = self.dp_tree.set(iid, "keep")
        new = "behalten" if cur == "löschen" else "löschen"
        self.dp_tree.set(iid, "keep", new)
        self.dp_tree.item(iid, tags=("del",) if new == "löschen" else ())

    def delete_dupes(self):
        t = self.dp_tree
        # Sicherheitsprüfung: in jeder Gruppe muss mindestens eine Datei behalten werden
        group_ok = True
        current_keep = None
        for iid in t.get_children():
            if "group" in t.item(iid, "tags"):
                if current_keep is False:
                    group_ok = False
                current_keep = False
            elif t.set(iid, "keep") == "behalten":
                current_keep = True
        if current_keep is False:
            group_ok = False
        if not group_ok:
            messagebox.showerror(APP_TITLE, "In mindestens einer Gruppe sind alle Dateien zum Löschen markiert. "
                                 "Bitte pro Gruppe mindestens eine Datei behalten.")
            return
        paths = [t.set(i, "path") for i in t.get_children() if t.set(i, "keep") == "löschen"]
        if not paths:
            messagebox.showinfo(APP_TITLE, "Keine Dateien zum Löschen markiert.")
            return

        def after(deleted):
            for i in t.get_children():
                if t.set(i, "path") in deleted:
                    t.delete(i)
        self.delete_files(t, paths=paths, after=after)

    # ======================================================================
    # Reiter: Cache
    # ======================================================================
    def _build_cache_tab(self):
        f = ttk.Frame(self.nb, padding=12)
        self.nb.add(f, text="Cache")
        ttk.Label(f, text=(
            "Leert den Cache (Zwischenspeicher) aller Apps auf einmal. Dabei gehen keine persönlichen Daten "
            "verloren, Apps laden Bilder & Co. nur beim nächsten Öffnen neu.\n\n"
            "Ohne Root erlaubt Android das nur für alle Apps gemeinsam. Willst du die kompletten Daten einer "
            "einzelnen App zurücksetzen, geht das im Reiter 'Apps' mit 'App-Daten löschen'.\n\n"
            "Zusätzlich räumt der Knopf die Miniaturbilder-Ablage (.thumbnails) auf, die Android bei Bedarf neu erstellt."),
            wraplength=900, justify="left").pack(anchor="w")
        self.cache_thumbs = tk.BooleanVar(value=True)
        ttk.Checkbutton(f, text="Auch Miniaturbilder (DCIM/.thumbnails, Pictures/.thumbnails) löschen",
                        variable=self.cache_thumbs).pack(anchor="w", pady=8)
        ttk.Button(f, text="Cache jetzt leeren", command=self.clear_cache).pack(anchor="w")
        self.cache_result = ttk.Label(f, text="", font=("Segoe UI", 11, "bold"))
        self.cache_result.pack(anchor="w", pady=12)

    def clear_cache(self):
        if not self.need_device():
            return
        thumbs = self.cache_thumbs.get()

        def job():
            before = parse_df(self.adb.shell("df -k /data"))
            sizes = parse_diskstats(self.adb.shell("dumpsys diskstats", timeout=120))
            cache_total = sum(c for a, d, c in sizes.values())
            self.adb.shell("pm trim-caches 9999G", timeout=600)
            if thumbs:
                self.adb.shell("rm -rf /sdcard/DCIM/.thumbnails/* /sdcard/Pictures/.thumbnails/* 2>/dev/null")
            time.sleep(2)
            after = parse_df(self.adb.shell("df -k /data"))
            return before, after, cache_total

        def done(res):
            before, after, cache_total = res
            if before and after:
                gained = after[2] - before[2]
                self.cache_result.config(text="Fertig. Freier Speicher vorher: %s, jetzt: %s (%s gewonnen)."
                                         % (human(before[2]), human(after[2]), human(max(0, gained))))
            else:
                self.cache_result.config(text="Fertig. (Cache vorher ca. %s)" % human(cache_total))
            self.update_free()
        self.run_bg("Leere Cache", job, done)

    # ======================================================================
    # Reiter: Backup
    # ======================================================================
    def _build_backup_tab(self):
        f = ttk.Frame(self.nb, padding=12)
        self.nb.add(f, text="Backup")
        ttk.Label(f, text=("Kopiert Fotos und Dateien vom Handy auf den PC. Es werden nur neue oder geänderte "
                           "Dateien übertragen, ein zweiter Lauf geht also schnell. Auf dem Handy wird nichts "
                           "gelöscht.\nFür große Mengen ist USB deutlich schneller als das Netzwerk."),
                  wraplength=900, justify="left").pack(anchor="w")
        box = ttk.Frame(f)
        box.pack(fill="x", pady=8)
        self.bk_dirs = {}
        for d in DEFAULT_MEDIA_DIRS:
            v = tk.BooleanVar(value=d in ("DCIM", "Pictures", "Download", "Documents"))
            self.bk_dirs[d] = v
            ttk.Checkbutton(box, text=d, variable=v).pack(side="left")
        row = ttk.Frame(f)
        row.pack(fill="x", pady=4)
        ttk.Label(row, text="Zielordner auf dem PC:").pack(side="left")
        default_target = self._load_setting("backup_dir", os.path.join(os.path.expanduser("~"), "Pictures", "Handy-Backup"))
        self.bk_target = tk.StringVar(value=default_target)
        ttk.Entry(row, textvariable=self.bk_target, width=70).pack(side="left", padx=6)
        ttk.Button(row, text="Ändern ...", command=self._pick_backup_dir).pack(side="left")
        ttk.Button(f, text="Backup starten", command=self.backup).pack(anchor="w", pady=8)
        self.bk_log = tk.Text(f, height=14, state="disabled")
        self.bk_log.pack(fill="both", expand=True)

    def _pick_backup_dir(self):
        d = filedialog.askdirectory(title="Zielordner für das Backup")
        if d:
            self.bk_target.set(d)

    def bk_write(self, text):
        self.bk_log.config(state="normal")
        self.bk_log.insert("end", text + "\n")
        self.bk_log.see("end")
        self.bk_log.config(state="disabled")

    def backup(self):
        if not self.need_device():
            return
        dirs = [d for d, v in self.bk_dirs.items() if v.get()]
        target = self.bk_target.get().strip()
        if not dirs or not target:
            return
        self._save_setting("backup_dir", target)

        def job():
            os.makedirs(target, exist_ok=True)
            paths = " ".join(sh_quote("/sdcard/" + d + "/") for d in dirs)
            out = self.adb.shell("find %s -type f -not -path '*/.thumbnails/*' -not -path '*/.trashed*' "
                                 "-exec stat -c '%%s|%%Y|%%n' {} + 2>/dev/null" % paths, timeout=900)
            files = parse_stat_lines(out)
            todo = []
            for p, s, m in files:
                rel = p[len("/sdcard/"):] if p.startswith("/sdcard/") else p.lstrip("/")
                local = os.path.join(target, *rel.split("/"))
                try:
                    st = os.stat(local)
                    if st.st_size == s:
                        continue
                except OSError:
                    pass
                todo.append((p, local, s))
            total = sum(s for p, l, s in todo)
            self.ui(self.bk_write, "%d Dateien auf dem Handy, davon %d neu/geändert (%s)." %
                    (len(files), len(todo), human(total)))
            done_bytes, errors, t0 = 0, 0, time.time()
            for i, (p, local, s) in enumerate(todo, 1):
                os.makedirs(os.path.dirname(local), exist_ok=True)
                ok, msg = self.adb.pull(p, local)
                if not ok:
                    errors += 1
                    self.ui(self.bk_write, "FEHLER: %s - %s" % (p, msg))
                done_bytes += s
                pct = 100.0 * done_bytes / max(1, total)
                speed = done_bytes / max(0.1, time.time() - t0)
                self.ui(self.progress.config, {"value": pct})
                self.ui(self.status.set, "Backup: %d/%d Dateien, %s von %s (%s/s)" %
                        (i, len(todo), human(done_bytes), human(total), human(speed)))
            return len(todo), errors, total

        def done(res):
            n, errors, total = res
            self.bk_write("Fertig: %d Dateien (%s) gesichert, %d Fehler. Ziel: %s" % (n - errors, human(total), errors, target))
        self.run_bg("Backup", job, done, determinate=True)


def main():
    adb = find_adb()
    app = App(adb)
    app.mainloop()


if __name__ == "__main__":
    main()
