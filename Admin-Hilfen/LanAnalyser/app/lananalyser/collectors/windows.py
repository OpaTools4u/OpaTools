"""Windows-Tiefenscan: führt windows_inventory.ps1 lokal oder per PowerShell-Remoting (WinRM) aus."""
from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

from .local import IS_WINDOWS, NO_WINDOW

SCRIPT = Path(__file__).with_name("windows_inventory.ps1")

# Abschnitte, die immer Listen sind (PowerShell macht aus einer Liste mit einem Eintrag ein Einzelobjekt)
LISTS = ("cpu", "disks", "smart", "volumes", "gpu", "monitors", "peripherals", "network", "nics", "connections",
         "software", "hotfixes", "update_history", "missing_updates", "antivirus", "firewall", "bitlocker",
         "autostart", "services", "logged_on", "profiles", "local_users", "local_groups", "events")


def _normalize(data: dict) -> dict:
    for k in LISTS:
        v = data.get(k)
        if v is None and k in data:
            data[k] = []
        elif isinstance(v, dict):
            data[k] = [v]
    mem = data.get("memory")
    if isinstance(mem, dict) and isinstance(mem.get("modules"), dict):
        mem["modules"] = [mem["modules"]]
    for g in data.get("local_groups") or []:
        if isinstance(g.get("members"), str):
            g["members"] = [g["members"]]
    return data


def _parse(text: str) -> dict:
    text = text.strip().lstrip("﻿")
    start = text.find("{")
    if start < 0:
        raise RuntimeError("Keine Daten vom Inventar-Skript: " + text[:300])
    return _normalize(json.loads(text[start:]))


def run_local(missing_updates: bool = False, timeout: int = 600) -> dict:
    if not IS_WINDOWS:
        raise RuntimeError("Lokaler Windows-Scan ist nur unter Windows möglich")
    cmd = ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(SCRIPT)]
    if missing_updates:
        cmd.append("-MissingUpdates")
    p = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout, creationflags=NO_WINDOW)
    out = p.stdout.decode("utf-8", errors="replace")
    if not out.strip():
        raise RuntimeError("PowerShell lieferte nichts: " + p.stderr.decode("cp850", errors="replace")[:400])
    return _parse(out)


def run_remote(host: str, user: str, password: str, missing_updates: bool = False) -> dict:
    """Per WinRM (HTTP 5985, Nachricht per NTLM verschlüsselt). Ziel braucht 'Enable-PSRemoting'."""
    from pypsrp.client import Client

    script = SCRIPT.read_text(encoding="utf-8-sig")
    if missing_updates:
        script = script.replace("param([switch]$MissingUpdates)", "$MissingUpdates = $true", 1)
    client = Client(host, username=user, password=password, ssl=False, auth="negotiate", encryption="auto",
                    operation_timeout=60, read_timeout=120, connection_timeout=10)
    output, streams, had_errors = client.execute_ps(script)
    if not output.strip():
        errs = "; ".join(str(e) for e in streams.error[:3]) if streams and streams.error else "keine Ausgabe"
        raise RuntimeError(f"Fernabfrage ohne Ergebnis: {errs}")
    return _parse(output)


def summary(inv: dict) -> dict:
    """Die wichtigsten Felder für die Geräteliste."""
    sys_ = inv.get("system") or {}
    os_ = inv.get("os") or {}
    bios = inv.get("bios") or {}
    os_text = None
    if os_.get("caption"):
        os_text = os_["caption"].replace("Microsoft ", "")
        if os_.get("display_version"):
            os_text += f" {os_['display_version']}"
        if os_.get("build"):
            os_text += f" (Build {os_['build']}{'.' + str(os_['ubr']) if os_.get('ubr') else ''})"
    serial = sys_.get("serial") or bios.get("serial")
    if serial and serial.strip().lower() in ("", "to be filled by o.e.m.", "default string", "system serial number", "0"):
        serial = None
    return {
        "name": sys_.get("name"), "vendor": sys_.get("manufacturer"), "model": sys_.get("model"), "serial": serial,
        "os": os_text, "workgroup": sys_.get("domain") if sys_.get("part_of_domain") else sys_.get("workgroup"),
        "firmware": f"BIOS {bios['version']}" if bios.get("version") else None,
    }


if __name__ == "__main__":  # manueller Test: python -m lananalyser.collectors.windows
    print(json.dumps(run_local("--missing" in sys.argv), indent=1, ensure_ascii=False)[:5000])
