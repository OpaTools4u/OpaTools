"""SSDP / UPnP: Router, Fernseher, Mediaplayer, NAS und Drucker beschreiben sich hier mit Hersteller, Modell und oft Seriennummer."""
from __future__ import annotations

import socket
import time
import urllib.request
import xml.etree.ElementTree as ET
from urllib.parse import urlparse

MSEARCH = (
    "M-SEARCH * HTTP/1.1\r\n"
    "HOST: 239.255.255.250:1900\r\n"
    'MAN: "ssdp:discover"\r\n'
    "MX: 2\r\n"
    "ST: ssdp:all\r\n\r\n"
).encode()


def _fetch_description(url: str) -> dict:
    try:
        with urllib.request.urlopen(url, timeout=3) as r:
            root = ET.fromstring(r.read(200_000))
    except Exception:
        return {}
    dev = None
    for el in root.iter():
        if el.tag.endswith("device"):
            dev = el
            break
    if dev is None:
        return {}
    out = {}
    for child in dev:
        tag = child.tag.split("}")[-1]
        if tag in ("friendlyName", "manufacturer", "modelName", "modelNumber", "modelDescription",
                   "serialNumber", "deviceType", "presentationURL") and child.text:
            out[tag] = child.text.strip()
    return out


def discover(duration: float = 4.0) -> dict[str, dict]:
    """Liefert {ip: {"server": ..., "st": [...], "description": {...}}}. Synchron (in Thread aufrufen)."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 2)
    sock.settimeout(0.5)
    found: dict[str, dict] = {}
    locations: dict[str, str] = {}
    try:
        for _ in range(2):
            sock.sendto(MSEARCH, ("239.255.255.250", 1900))
        end = time.time() + duration
        while time.time() < end:
            try:
                data, (ip, _) = sock.recvfrom(4096)
            except socket.timeout:
                continue
            except OSError:
                continue
            headers = {}
            for line in data.decode("utf-8", errors="replace").split("\r\n")[1:]:
                if ":" in line:
                    k, v = line.split(":", 1)
                    headers[k.strip().lower()] = v.strip()
            entry = found.setdefault(ip, {"server": None, "st": [], "description": {}})
            entry["server"] = entry["server"] or headers.get("server")
            st = headers.get("st")
            if st and st not in entry["st"] and len(entry["st"]) < 15:
                entry["st"].append(st)
            loc = headers.get("location")
            if loc and ip not in locations and urlparse(loc).hostname == ip:
                locations[ip] = loc
    finally:
        sock.close()
    for ip, loc in locations.items():
        found[ip]["description"] = _fetch_description(loc)
    return found
