"""Einmalige Einrichtung der Hilfsprogramme: Android Platform-Tools (adb, von Google) und scrcpy (von GitHub).

Beide werden nicht mit dem TV-Tool weitergegeben, sondern beim ersten Bedarf direkt beim Hersteller geladen
und geprueft (adb: digitale Signatur von Google, scrcpy: SHA-256 laut GitHub-Release).
"""
from __future__ import annotations

import hashlib
import io
import json
import os
import shutil
import subprocess
import urllib.request
import zipfile
from pathlib import Path

BASE = Path(__file__).resolve().parent
TOOLS = BASE / "tools"
UA = {"User-Agent": "TV-Tool/1.0"}
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
PLATFORM_TOOLS_URL = "https://dl.google.com/android/repository/platform-tools-latest-windows.zip"
SCRCPY_API = "https://api.github.com/repos/Genymobile/scrcpy/releases/latest"

status = {"adb": {"state": "idle", "msg": ""}, "scrcpy": {"state": "idle", "msg": ""}}


def _download(url: str, label: str, key: str) -> bytes:
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=300) as r:
        total = int(r.headers.get("Content-Length") or 0)
        buf = bytearray()
        while chunk := r.read(1 << 20):
            buf += chunk
            if total:
                status[key]["msg"] = f"Lade {label} ... {len(buf) / total:.0%}"
    return bytes(buf)


def _extract(data: bytes, dest: Path) -> None:
    """ZIP entpacken; ein einzelner Oberordner im Archiv wird weggelassen."""
    tmp = dest.with_name(dest.name + ".neu")
    shutil.rmtree(tmp, ignore_errors=True)
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        for m in z.namelist():
            if m.startswith("/") or ".." in Path(m).parts:
                raise RuntimeError("Unerwarteter Inhalt im Archiv")
        z.extractall(tmp)
    items = list(tmp.iterdir())
    root = items[0] if len(items) == 1 and items[0].is_dir() else tmp
    shutil.rmtree(dest, ignore_errors=True)
    shutil.move(str(root), str(dest))
    shutil.rmtree(tmp, ignore_errors=True)


def _signed_by_google(exe: Path) -> bool:
    ps = ("$s = Get-AuthenticodeSignature -LiteralPath $env:TVTOOL_CHECK; "
          "if ($s.Status -eq 'Valid' -and $s.SignerCertificate.Subject -like 'CN=Google LLC*') { 'SIGNATUR-OK' } else { $s.Status }")
    # PSModulePath entfernen: ein von PowerShell 7 geerbter Wert verhindert sonst das Laden der Windows-PowerShell-Module
    env = {k: v for k, v in os.environ.items() if k.upper() != "PSMODULEPATH"} | {"TVTOOL_CHECK": str(exe)}
    r = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", ps], capture_output=True,
                       timeout=60, creationflags=NO_WINDOW, env=env)
    return "SIGNATUR-OK" in r.stdout.decode("utf-8", "replace")


def install_adb() -> Path:
    s = status["adb"]
    s.update(state="loading", msg="Lade Android Platform-Tools von Google ...")
    try:
        data = _download(PLATFORM_TOOLS_URL, "Platform-Tools", "adb")
        s["msg"] = "Pruefe und entpacke ..."
        dest = TOOLS / "platform-tools"
        _extract(data, dest)
        exe = dest / "adb.exe"
        if not exe.exists():
            raise RuntimeError("adb.exe nicht im Paket gefunden")
        if not _signed_by_google(exe):
            shutil.rmtree(dest, ignore_errors=True)
            raise RuntimeError("Die digitale Signatur von adb.exe ist ungueltig, Datei verworfen.")
        s.update(state="done", msg="Platform-Tools eingerichtet.")
        return exe
    except Exception as err:  # noqa: BLE001
        s.update(state="error", msg=f"Einrichtung fehlgeschlagen: {err}")
        raise


def install_scrcpy() -> Path:
    s = status["scrcpy"]
    s.update(state="loading", msg="Suche aktuelle scrcpy-Version ...")
    try:
        rel = json.load(urllib.request.urlopen(urllib.request.Request(SCRCPY_API, headers=UA), timeout=30))
        asset = next(a for a in rel["assets"] if a["name"].startswith("scrcpy-win64") and a["name"].endswith(".zip"))
        digest = (asset.get("digest") or "").removeprefix("sha256:")
        if not digest:
            raise RuntimeError("GitHub liefert keine Pruefsumme fuer das Paket")
        data = _download(asset["browser_download_url"], f"scrcpy {rel['tag_name']}", "scrcpy")
        if hashlib.sha256(data).hexdigest() != digest:
            raise RuntimeError("Pruefsumme von scrcpy stimmt nicht, Datei verworfen.")
        dest = TOOLS / "scrcpy"
        _extract(data, dest)
        exe = dest / "scrcpy.exe"
        if not exe.exists():
            raise RuntimeError("scrcpy.exe nicht im Paket gefunden")
        s.update(state="done", msg=f"scrcpy {rel['tag_name']} eingerichtet.")
        return exe
    except StopIteration:
        s.update(state="error", msg="Kein Windows-Paket im scrcpy-Release gefunden.")
        raise RuntimeError(s["msg"])
    except Exception as err:  # noqa: BLE001
        s.update(state="error", msg=f"Einrichtung fehlgeschlagen: {err}")
        raise


def find_scrcpy() -> Path | None:
    for p in (TOOLS / "scrcpy" / "scrcpy.exe", BASE.parent / "scrcpy" / "scrcpy.exe"):
        if p.exists():
            return p
    return None
