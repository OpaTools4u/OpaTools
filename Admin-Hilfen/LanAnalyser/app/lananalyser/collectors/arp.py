"""ARP-Tabelle des eigenen Rechners auslesen (nach dem Ping-Sweep ist sie gut gefüllt)."""
from __future__ import annotations

import re
from pathlib import Path

from .local import IS_WINDOWS, norm_mac, run

_LINE = re.compile(r"(\d+\.\d+\.\d+\.\d+)\s+.*?([0-9a-fA-F]{2}(?:[-:][0-9a-fA-F]{2}){5})")


async def table() -> dict[str, str]:
    """Liefert {ip: mac}."""
    result: dict[str, str] = {}
    if IS_WINDOWS:
        text = await run(["arp", "-a"])
    else:
        p = Path("/proc/net/arp")
        text = p.read_text() if p.exists() else await run(["ip", "neigh"])
    for line in text.splitlines():
        m = _LINE.search(line)
        if not m:
            continue
        ip, mac = m.group(1), norm_mac(m.group(2))
        if mac and not ip.endswith(".255") and not ip.startswith(("224.", "239.")):
            result[ip] = mac
    return result
