"""Informationen über den Rechner, auf dem LanAnalyser läuft, und das lokale Netz."""
from __future__ import annotations

import asyncio
import ipaddress
import platform
import re
import socket
import subprocess
import sys
import uuid

IS_WINDOWS = sys.platform.startswith("win")
NO_WINDOW = 0x08000000 if IS_WINDOWS else 0  # CREATE_NO_WINDOW: keine aufblitzenden Konsolenfenster


def norm_mac(mac: str | None) -> str | None:
    if not mac:
        return None
    hexdigits = re.sub(r"[^0-9a-fA-F]", "", mac)
    if len(hexdigits) != 12:
        return None
    mac = ":".join(hexdigits[i:i + 2] for i in range(0, 12, 2)).upper()
    if mac in ("FF:FF:FF:FF:FF:FF", "00:00:00:00:00:00"):
        return None
    return mac


def is_random_mac(mac: str | None) -> bool:
    """Lokal verwaltete MAC (zweites Bit des ersten Bytes) = meist Privatsphäre-MAC eines Handys."""
    if not mac:
        return False
    return bool(int(mac[:2], 16) & 0x02)


def local_ip() -> str | None:
    """Ermittelt die eigene LAN-IP, ohne Pakete zu senden (UDP connect setzt nur die Route)."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("192.0.2.1", 9))
        return s.getsockname()[0]
    except OSError:
        return None
    finally:
        s.close()


def own_mac() -> str | None:
    node = uuid.getnode()
    if (node >> 40) & 0x01:  # uuid liefert bei Fehlschlag eine Zufallszahl mit Multicast-Bit
        return None
    return norm_mac(f"{node:012x}")


async def run(cmd: list[str], timeout: float = 15) -> str:
    try:
        proc = await asyncio.create_subprocess_exec(
            *cmd, stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT,
            creationflags=NO_WINDOW,
        )
    except (FileNotFoundError, PermissionError):
        return ""  # Befehl nicht vorhanden – Collector arbeitet ohne diese Information weiter
    try:
        out, _ = await asyncio.wait_for(proc.communicate(), timeout)
    except asyncio.TimeoutError:
        proc.kill()
        return ""
    enc = "cp850" if IS_WINDOWS else "utf-8"
    return out.decode(enc, errors="replace")


async def default_gateway() -> str | None:
    if IS_WINDOWS:
        out = await run(["route", "print", "-4", "0.0.0.0"])
        m = re.search(r"^\s*0\.0\.0\.0\s+0\.0\.0\.0\s+(\d+\.\d+\.\d+\.\d+)", out, re.M)
        return m.group(1) if m else None
    out = await run(["ip", "-4", "route", "show", "default"])
    m = re.search(r"default via (\d+\.\d+\.\d+\.\d+)", out)
    return m.group(1) if m else None


async def local_prefix(ip: str) -> int:
    """Liest die Präfixlänge des Interfaces mit dieser IP; Standard /24."""
    try:
        if IS_WINDOWS:
            out = await run(["ipconfig"])
            # Block mit unserer IP suchen, dann die nächste Subnetzmaske
            idx = out.find(ip)
            if idx >= 0:
                m = re.search(r"(\d+\.\d+\.\d+\.\d+)", out[idx + len(ip):])
                if m and m.group(1).startswith("255."):
                    return ipaddress.IPv4Network(f"0.0.0.0/{m.group(1)}").prefixlen
        else:
            out = await run(["ip", "-4", "-o", "addr"])
            m = re.search(re.escape(ip) + r"/(\d+)", out)
            if m:
                return int(m.group(1))
    except Exception:
        pass
    return 24


async def info() -> dict:
    ip = local_ip()
    gw = await default_gateway()
    prefix = await local_prefix(ip) if ip else 24
    net = str(ipaddress.ip_interface(f"{ip}/{prefix}").network) if ip else None
    return {
        "hostname": socket.gethostname(),
        "ip": ip,
        "mac": own_mac(),
        "gateway": gw,
        "network": net,
        "os": f"{platform.system()} {platform.release()} ({platform.version()})",
        "arch": platform.machine(),
    }
