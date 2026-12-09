"""Gerätetyp aus den gesammelten Hinweisen ableiten (Heuristik, im UI jederzeit korrigierbar)."""
from __future__ import annotations

TYPES = {
    "router": "Router", "repeater": "Repeater / Mesh", "switch": "Switch", "accesspoint": "Access Point",
    "pc": "PC / Notebook", "server": "Server", "nas": "NAS", "printer": "Drucker",
    "phone": "Smartphone", "tablet": "Tablet", "tv": "Fernseher", "media": "Mediaplayer / Lautsprecher",
    "camera": "Kamera", "smarthome": "Smart Home", "console": "Spielkonsole", "plc": "SPS / Industrie",
    "hypervisor": "VM-Host", "unknown": "Unbekannt",
}


def _has(text: str, *words: str) -> bool:
    return any(w in text for w in words)


def guess(o: dict) -> str:
    ports = set(o.get("ports") or [])
    services = " ".join((o.get("mdns") or {}).get("services", [])).lower()
    txt = (o.get("mdns") or {}).get("txt", {})
    ssdp = o.get("ssdp") or {}
    desc = ssdp.get("description") or {}
    st = " ".join(ssdp.get("st") or []).lower()
    vendor = (o.get("vendor") or "").lower()
    name = (o.get("name") or "").lower()
    model = " ".join(str(x) for x in (desc.get("modelName"), desc.get("modelDescription"), txt.get("md"),
                                       txt.get("model"), txt.get("ty"))).lower()
    blob = " ".join((vendor, name, model, services, st, (ssdp.get("server") or "").lower()))

    if o.get("is_gateway"):
        return "router"
    sn = o.get("snmp") or {}
    if sn.get("printer"):
        return "printer"
    if sn.get("fdb") and len(sn.get("interfaces") or []) >= 5:
        return "router" if sn.get("routes") and len(sn["routes"]) > 3 and "router" in blob else "switch"
    if _has(vendor, "avm") and _has(blob, "repeater", "fritz!repeater", "powerline", "fritz!powerline"):
        return "repeater"
    if 102 in ports or 502 in ports or 44818 in ports or _has(vendor, "siemens", "phoenix contact", "wago", "beckhoff", "rockwell"):
        return "plc"
    if 8006 in ports or _has(blob, "esxi", "vmware esx", "proxmox", "hyper-v"):
        return "hypervisor"
    if _has(services, "_ipp", "_printer", "_pdl-datastream", "_uscan", "_scanner") or 9100 in ports or 515 in ports \
            or _has(blob, "printer", "drucker", "laserjet", "officejet", "brother", "epson", "kyocera", "canon mf"):
        return "printer"
    if 5000 in ports and 5001 in ports or _has(blob, "synology", "qnap", "diskstation", "nas", "_adisk"):
        return "nas"
    if _has(blob, "playstation", "xbox", "nintendo"):
        return "console"
    if 554 in ports or _has(blob, "camera", "kamera", "ipcam", "hikvision", "reolink", "axis comm", "dahua"):
        return "camera"
    if _has(services, "_googlecast", "_airplay", "_raop", "_sonos", "_spotify", "_amzn-wplay") or \
            _has(blob, "mediarenderer", "sonos", "chromecast", "fire tv", "roku", "apple tv"):
        if _has(blob, "tv", "bravia", "webos", "tizen", "samsung electronics", "lg electronics", "philips tv"):
            return "tv"
        return "media"
    if _has(blob, "smart tv", "bravia", "webos", "tizen"):
        return "tv"
    if _has(services, "_hap", "_homekit", "_hue", "_matter", "_esphome", "_home-assistant") or 8123 in ports or 1883 in ports or \
            _has(blob, "shelly", "tasmota", "espressif", "tuya", "philips lighting", "signify", "homematic", "eq-3", "fritz!dect"):
        return "smarthome"
    if _has(blob, "switch", "netgear gs", "tp-link tl-sg", "zyxel gs"):
        return "switch"
    if _has(blob, "unifi", "access point", "ubiquiti"):
        return "accesspoint"
    if 62078 in ports or _has(blob, "iphone", "android", "galaxy", "pixel", "smartphone", "handy", "zufällige mac"):
        if _has(blob, "ipad", "tablet", "tab "):
            return "tablet"
        return "phone"
    if _has(blob, "ipad", "tablet"):
        return "tablet"
    if 3389 in ports or 445 in ports or 135 in ports or o.get("netbios") or _has(services, "_workstation", "_companion-link") or \
            _has(blob, "macbook", "imac", "desktop", "laptop", "notebook", "-pc"):
        if 3389 not in ports and _has(blob, "server", "srv"):
            return "server"
        return "pc"
    if 22 in ports and _has(blob, "raspberry", "linux", "ubuntu", "debian"):
        return "server"
    return "unknown"
