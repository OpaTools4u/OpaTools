"""mDNS / Bonjour: Drucker, Apple-Geräte, Chromecast, Sonos, NAS, Smart-Home melden sich hier mit Dienst und Modell."""
from __future__ import annotations

import time

from zeroconf import ServiceBrowser, ServiceListener, Zeroconf, ZeroconfServiceTypes

# Wird immer abgefragt, auch wenn die Typ-Suche nichts liefert
KNOWN_TYPES = [
    "_workstation._tcp.local.", "_smb._tcp.local.", "_ssh._tcp.local.", "_http._tcp.local.",
    "_ipp._tcp.local.", "_ipps._tcp.local.", "_printer._tcp.local.", "_pdl-datastream._tcp.local.",
    "_scanner._tcp.local.", "_uscan._tcp.local.", "_airplay._tcp.local.", "_raop._tcp.local.",
    "_googlecast._tcp.local.", "_spotify-connect._tcp.local.", "_sonos._tcp.local.",
    "_hap._tcp.local.", "_homekit._tcp.local.", "_hue._tcp.local.", "_matter._tcp.local.",
    "_device-info._tcp.local.", "_companion-link._tcp.local.", "_adisk._tcp.local.",
    "_afpovertcp._tcp.local.", "_nfs._tcp.local.", "_esphomelib._tcp.local.", "_home-assistant._tcp.local.",
    "_mqtt._tcp.local.", "_rfb._tcp.local.", "_daap._tcp.local.", "_amzn-wplay._tcp.local.",
]


class _Collector(ServiceListener):
    def __init__(self, zc: Zeroconf):
        self.zc = zc
        self.found: list[tuple[str, str]] = []

    def add_service(self, zc, type_, name):
        self.found.append((type_, name))

    def update_service(self, zc, type_, name):
        pass

    def remove_service(self, zc, type_, name):
        pass


def _decode(v):
    if isinstance(v, bytes):
        return v.decode("utf-8", errors="replace")
    return v


def browse(duration: float = 5.0) -> dict[str, dict]:
    """Liefert {ip: {"hostname", "services": [...], "txt": {...}}}. Läuft synchron (in einem Thread aufrufen)."""
    zc = Zeroconf()
    try:
        try:
            types = set(ZeroconfServiceTypes.find(zc=zc, timeout=2.5))
        except Exception:
            types = set()
        types |= set(KNOWN_TYPES)
        listener = _Collector(zc)
        browsers = [ServiceBrowser(zc, t, listener) for t in types]
        time.sleep(duration)
        result: dict[str, dict] = {}
        for type_, name in listener.found:
            info = zc.get_service_info(type_, name, timeout=1500)
            if not info:
                continue
            txt = {(_decode(k) or ""): _decode(v) for k, v in (info.properties or {}).items()}
            for ip in info.parsed_addresses():
                if ":" in ip:  # nur IPv4
                    continue
                entry = result.setdefault(ip, {"hostname": None, "services": [], "txt": {}, "instance": None})
                if info.server:
                    entry["hostname"] = info.server.rstrip(".").removesuffix(".local")
                svc = type_.removesuffix(".local.").strip(".")
                if svc not in entry["services"]:
                    entry["services"].append(svc)
                entry["instance"] = entry["instance"] or name.split("." + type_)[0].split(".")[0]
                for k, v in txt.items():
                    if k and v and isinstance(v, str) and len(v) < 200:
                        entry["txt"].setdefault(k, v)
        for b in browsers:
            b.cancel()
        return result
    finally:
        zc.close()
