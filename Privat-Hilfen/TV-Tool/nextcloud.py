"""Nextcloud-Konten verwalten und als Kodi-Quellen (WebDAV) auf die TVs schreiben."""
from __future__ import annotations

import base64
import ctypes
import ctypes.wintypes as wt
import datetime as dt
import json
import ssl
import tempfile
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path
from urllib.parse import quote, unquote, urlparse

import tvtool as core

CONFIG = core.BASE / "nextcloud.json"
BACKUPS = core.BASE / "backups"
KODI_PKG = "org.xbmc.kodi"
KODI_USERDATA = "/sdcard/Android/data/org.xbmc.kodi/files/.kodi/userdata"
TYPES = {"pictures": "Bilder", "video": "Videos", "music": "Musik"}
UA = {"User-Agent": "TV-Tool/1.0", "OCS-APIRequest": "true"}


# ------------------------------------------------- Passwort verschluesselt ablegen (Windows DPAPI)
class _Blob(ctypes.Structure):
    _fields_ = [("cbData", wt.DWORD), ("pbData", ctypes.POINTER(ctypes.c_char))]


def _dpapi(data: bytes, protect: bool) -> bytes:
    buf = ctypes.create_string_buffer(data, len(data))
    blob_in, blob_out = _Blob(len(data), ctypes.cast(buf, ctypes.POINTER(ctypes.c_char))), _Blob()
    fn = ctypes.windll.crypt32.CryptProtectData if protect else ctypes.windll.crypt32.CryptUnprotectData
    if not fn(ctypes.byref(blob_in), None, None, None, None, 0, ctypes.byref(blob_out)):
        raise OSError("Windows-Verschluesselung fehlgeschlagen")
    try:
        return ctypes.string_at(blob_out.pbData, blob_out.cbData)
    finally:
        ctypes.windll.kernel32.LocalFree(blob_out.pbData)


def encrypt(pw: str) -> str:
    return base64.b64encode(_dpapi(pw.encode("utf-8"), True)).decode()


def decrypt(enc: str) -> str:
    return _dpapi(base64.b64decode(enc), False).decode("utf-8")


# ----------------------------------------------------------------- Konten
def load() -> dict:
    return core.load_json(CONFIG, {"accounts": []})


def save(cfg: dict) -> None:
    core.save_json(CONFIG, cfg)


def public(cfg: dict) -> dict:
    """Konfiguration ohne Passwoerter (fuer die Oberflaeche)."""
    return {"accounts": [{k: v for k, v in a.items() if k != "password"} | {"hasPassword": bool(a.get("password"))}
                         for a in cfg["accounts"]]}


def base_url(url: str) -> str:
    url = url.strip().rstrip("/")
    if not url.startswith(("http://", "https://")):
        url = "https://" + url
    for suffix in ("/index.php", "/remote.php/dav", "/remote.php/webdav"):
        if url.endswith(suffix):
            url = url[: -len(suffix)]
    return url


def _request(method: str, url: str, user: str, pw: str, body: bytes | None = None, headers: dict | None = None,
             timeout: int = 20):
    auth = base64.b64encode(f"{user}:{pw}".encode()).decode()
    req = urllib.request.Request(url, data=body, method=method,
                                 headers={**UA, "Authorization": f"Basic {auth}", **(headers or {})})
    return urllib.request.urlopen(req, timeout=timeout, context=ssl.create_default_context())


def check_login(url: str, user: str, pw: str) -> str:
    """Anmeldung pruefen, liefert die Nextcloud-Benutzer-ID (die steht im WebDAV-Pfad)."""
    url = base_url(url)
    try:
        with _request("GET", f"{url}/ocs/v1.php/cloud/user?format=json", user, pw) as r:
            data = json.load(r)
        return data["ocs"]["data"]["id"]
    except urllib.error.HTTPError as err:
        if err.code == 401:
            raise RuntimeError("Anmeldung abgelehnt: Benutzername oder App-Passwort falsch.") from err
        raise RuntimeError(f"Nextcloud antwortet mit Fehler {err.code}.") from err
    except (urllib.error.URLError, OSError) as err:
        raise RuntimeError(f"Nextcloud nicht erreichbar: {getattr(err, 'reason', err)}") from err


def list_folders(acc: dict, path: str = "") -> list[dict]:
    """Unterordner eines Nextcloud-Ordners (PROPFIND Depth 1)."""
    root = f"/remote.php/dav/files/{quote(acc['userId'])}/"
    url = base_url(acc["url"]) + root + quote(path.strip("/") + "/" if path.strip("/") else "")
    body = b'<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>'
    with _request("PROPFIND", url, acc["user"], decrypt(acc["password"]), body, {"Depth": "1"}) as r:
        tree = ET.fromstring(r.read())
    ns = {"d": "DAV:"}
    out = []
    for resp in tree.findall("d:response", ns):
        href = unquote(resp.findtext("d:href", "", ns))
        if resp.find(".//d:resourcetype/d:collection", ns) is None:
            continue
        rel = href.split(root, 1)[-1].strip("/")
        if rel == path.strip("/"):
            continue
        out.append({"path": rel, "name": rel.rsplit("/", 1)[-1]})
    return sorted(out, key=lambda f: f["name"].lower())


def kodi_url(acc: dict, folder: str, with_password: bool = True) -> str:
    u = urlparse(base_url(acc["url"]))
    scheme = "davs" if u.scheme == "https" else "dav"
    port = u.port or (443 if scheme == "davs" else 80)
    cred = f"{quote(acc['user'], safe='')}:{quote(decrypt(acc['password']), safe='')}@" if with_password else ""
    sub = u.path.rstrip("/")
    folder = "/".join(quote(p) for p in folder.strip("/").split("/") if p)
    return f"{scheme}://{cred}{u.hostname}:{port}{sub}/remote.php/dav/files/{quote(acc['userId'])}/{folder + '/' if folder else ''}"


# --------------------------------------------------------------- Kodi auf dem TV
def _domain(host: str) -> str:
    parts = (host or "").lower().split(".")
    return ".".join(parts[-2:])


def _source_host(path: str) -> str:
    try:
        return urlparse(path).hostname or ""
    except ValueError:
        return ""


DEFAULT_SOURCES = "<sources>" + "".join(
    f'<{s}><default pathversion="1"></default></{s}>' for s in ("programs", "video", "music", "pictures", "files", "games")) + "</sources>"


def _indent(el, level=0):
    pad = "\n" + "    " * level
    if len(el):
        if not (el.text or "").strip():
            el.text = pad + "    "
        for child in el:
            _indent(child, level + 1)
        if not (child.tail or "").strip():
            child.tail = pad
    if level and not (el.tail or "").strip():
        el.tail = pad


def build_sources(old_xml: str | None, accounts: list[dict]) -> tuple[str, list[str], list[str]]:
    """Alle WebDAV-Quellen zur Nextcloud-Domain ersetzen, Rest unveraendert lassen."""
    root = ET.fromstring(old_xml) if old_xml and old_xml.strip() else ET.fromstring(DEFAULT_SOURCES)
    domains = {_domain(urlparse(base_url(a["url"])).hostname) for a in accounts}
    removed, added = [], []
    for section in list(root):
        for src in list(section.findall("source")):
            path = src.findtext("path", "")
            if path.startswith(("dav://", "davs://")) and _domain(_source_host(path)) in domains:
                removed.append(f"{section.tag}: {src.findtext('name', '')}")
                section.remove(src)
    for acc in accounts:
        for f in acc.get("folders", []):
            section = root.find(f["type"])
            if section is None:
                section = ET.SubElement(root, f["type"])
                ET.SubElement(section, "default", pathversion="1")
            src = ET.SubElement(section, "source")
            ET.SubElement(src, "name").text = f["name"]
            ET.SubElement(src, "path", pathversion="1").text = kodi_url(acc, f["path"])
            ET.SubElement(src, "allowsharing").text = "true"
            added.append(f"{TYPES.get(f['type'], f['type'])}: {f['name']}")
    _indent(root)
    return ET.tostring(root, encoding="unicode") + "\n", removed, added


def clean_passwords(old_xml: str | None, accounts: list[dict]) -> str | None:
    """Alte, von Kodi gemerkte Passwoerter fuer die Nextcloud-Domain entfernen (die Zugangsdaten stehen jetzt in der Quelle)."""
    if not old_xml or not old_xml.strip():
        return None
    root = ET.fromstring(old_xml)
    domains = {_domain(urlparse(base_url(a["url"])).hostname) for a in accounts}
    for p in list(root.findall("path")):
        if _domain(_source_host(p.findtext("from", ""))) in domains:
            root.remove(p)
    _indent(root)
    return ET.tostring(root, encoding="unicode") + "\n"


def apply_to_tv(exe: str, tv: dict, progress=lambda msg: None) -> dict:
    cfg = load()
    accounts = [a for a in cfg["accounts"] if a.get("folders")]
    if not accounts:
        raise RuntimeError("Noch keine Nextcloud-Ordner ausgewaehlt.")
    adb = core.Adb(exe, tv)
    ok, msg = adb.connect()
    if not ok:
        raise RuntimeError(msg)
    if KODI_PKG not in adb.shell(f"pm list packages {KODI_PKG}"):
        raise RuntimeError("Kodi ist auf diesem TV nicht installiert. Bitte zuerst im Reiter „Installieren“ "
                           "ueber den Play Store installieren und einmal starten.")
    if "sources.xml" not in adb.shell(f"ls {KODI_USERDATA}/ 2>/dev/null") and \
            "guisettings.xml" not in adb.shell(f"ls {KODI_USERDATA}/ 2>/dev/null"):
        progress("Kodi wird einmal gestartet, damit es seine Ordner anlegt ...")
        adb.shell(f"am start -n {KODI_PKG}/.Splash")
        for _ in range(30):
            time.sleep(2)
            if "guisettings.xml" in adb.shell(f"ls {KODI_USERDATA}/ 2>/dev/null"):
                break
        time.sleep(3)
    progress("Kodi wird beendet ...")
    adb.shell(f"am force-stop {KODI_PKG}")
    old_sources = adb.shell(f"cat {KODI_USERDATA}/sources.xml 2>/dev/null")
    old_pw = adb.shell(f"cat {KODI_USERDATA}/passwords.xml 2>/dev/null")
    old_sources = old_sources if old_sources.lstrip().startswith("<") else None
    old_pw = old_pw if old_pw.lstrip().startswith("<") else None

    stamp = dt.datetime.now().strftime("%Y-%m-%d_%H%M%S")
    BACKUPS.mkdir(exist_ok=True)
    for name, content in (("sources.xml", old_sources), ("passwords.xml", old_pw)):
        if content:
            (BACKUPS / f"{core.slug(tv)}_{stamp}_{name}").write_text(content, encoding="utf-8")

    progress("Schreibe Quellen auf den TV ...")
    new_sources, removed, added = build_sources(old_sources, accounts)
    new_pw = clean_passwords(old_pw, accounts)
    adb.shell(f"mkdir -p {KODI_USERDATA}")
    with tempfile.TemporaryDirectory() as tmp:
        for name, content in (("sources.xml", new_sources), ("passwords.xml", new_pw)):
            if content is None:
                continue
            local = Path(tmp) / name
            local.write_text(content, encoding="utf-8")
            out = adb.run("-s", adb.serial, "push", str(local), f"{KODI_USERDATA}/{name}", timeout=60)
            if "pushed" not in out and "1 file" not in out:
                raise RuntimeError(f"Schreiben fehlgeschlagen: {out.strip()}")
    check = adb.shell(f"cat {KODI_USERDATA}/sources.xml")
    if "remote.php/dav/files" not in check:
        raise RuntimeError("Die Quellen wurden nicht korrekt gespeichert.")
    core.log_action(tv["name"], "nextcloud", f"{len(added)} Quellen", f"entfernt: {len(removed)}, Backup {stamp}")
    return {"added": added, "removed": removed, "backup": stamp}


def start_kodi(exe: str, tv: dict) -> None:
    core.Adb(exe, tv).shell(f"am start -n {KODI_PKG}/.Splash")


def restore_backup(exe: str, tv: dict) -> str:
    files = sorted(BACKUPS.glob(f"{core.slug(tv)}_*_sources.xml"))
    if not files:
        raise RuntimeError("Kein Backup fuer diesen TV vorhanden.")
    latest = files[-1]
    stamp = latest.name[len(core.slug(tv)) + 1:].rsplit("_sources.xml", 1)[0]
    adb = core.Adb(exe, tv)
    ok, msg = adb.connect()
    if not ok:
        raise RuntimeError(msg)
    adb.shell(f"am force-stop {KODI_PKG}")
    adb.run("-s", adb.serial, "push", str(latest), f"{KODI_USERDATA}/sources.xml", timeout=60)
    pw = BACKUPS / f"{core.slug(tv)}_{stamp}_passwords.xml"
    if pw.exists():
        adb.run("-s", adb.serial, "push", str(pw), f"{KODI_USERDATA}/passwords.xml", timeout=60)
    core.log_action(tv["name"], "nextcloud-backup", stamp, "wiederhergestellt")
    return stamp
