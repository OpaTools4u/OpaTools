"""FRITZ!Box-Paketmitschnitt.

Die FRITZ!Box kann selbst mitschneiden (sieht als Router den gesamten Verkehr – anders als ein
Sniffer auf einem einzelnen Rechner im geswitchten LAN). LanAnalyser stößt den Mitschnitt über die
klassische, stabile Schnittstelle `cgi-bin/capture_notimeout` an, speichert die .pcap-Datei und
zeigt sie puristisch an (einfacher pcap-Leser weiter unten). Für die Tiefenanalyse: .pcap in Wireshark.
"""
from __future__ import annotations

import os
import socket
import struct
import threading
import time
import urllib.parse
import urllib.request
from datetime import datetime

from . import db, fritzcaps, secretstore
from .collectors import fritz_traffic as ft

CAP_DIR = db.DATA_DIR / "captures"

# interne/uninteressante Schnittstellen aus der (sehr langen) Box-Liste ausblenden
_HIDE = __import__("re").compile(r"^(trace.*|miireg|xfrm|ip6tnl0|ing0|ppptty|soc0|bond0|wifi\d|net_upstream0|ppptty.*)$")

STATE: dict = {"running": False, "iface": None, "label": None, "started": None,
               "seconds": 0, "file": None, "bytes": 0, "error": None, "done": None}
_thread: threading.Thread | None = None
_iface_cache: list | None = None


def _cfg() -> dict:
    return {"host": db.get_setting("fritz_host", "fritz.box"),
            "user": db.get_setting("fritz_user", "")}


def _pw() -> str:
    return secretstore.get_secret("fritz_password") or ""


# ---------------------------------------------------------------- Schnittstellen ermitteln
import re as _re

_H3_RE = _re.compile(r"<h3>(.*?)</h3>", _re.S)
# <th>Label</th> … <button … name="start" … value="ifaceorminor">
_ROW_RE = _re.compile(r'<th>(.*?)</th>.*?name="start"[^>]*value="([^"]+)"', _re.S)


def _strip(s: str) -> str:
    return _re.sub(r"<[^>]+>", "", s).replace("&#39;", "'").replace("&amp;", "&").strip()


def interfaces(force: bool = False) -> list[dict]:
    """Verfügbare Mitschnitt-Schnittstellen der Box aus der Mitschnitt-Seite (data.lua?page=cap).

    Jede Zeile: <th>Klarname</th> … <button name="start" value="<ifaceorminor>">. Gruppiert nach den
    Abschnitten (Internet / Netzwerkschnittstellen / WLAN / USB …). Rein interne Schnittstellen
    (trace*, xfrm …) werden ausgeblendet.
    """
    global _iface_cache
    cfg = _cfg()
    if not db.get_setting("fritz_enabled", True) or fritzcaps.blocked("capture"):
        if fritzcaps.blocked("capture"):
            fritzcaps.mark("capture", False, "Testmodus")
        return [{"error": fritzcaps.reason("capture"), "unavailable": True}]
    if _iface_cache is not None and not force:
        return _iface_cache
    try:
        sid = ft.get_sid(cfg["host"], cfg["user"], _pw())
        html = ft.data_lua_text(cfg["host"], sid, "cap")
    except Exception as e:
        fritzcaps.mark("capture", False, fritzcaps._short(e))
        return [{"error": fritzcaps.reason("capture"), "unavailable": True}]

    sections = [(m.start(), _strip(m.group(1))) for m in _H3_RE.finditer(html)]

    def _group(pos: int) -> str:
        name = "Schnittstellen"
        for start, title in sections:
            if start < pos:
                name = title
            else:
                break
        return name

    out, seen = [], set()
    for m in _ROW_RE.finditer(html):
        label = _strip(m.group(1))
        val = m.group(2)
        if not val or val in seen or val.isdigit():
            continue
        seen.add(val)
        # reinen Interface-Namen (hinter "1-") gegen die Ausblend-Liste prüfen
        bare = val.split("-", 1)[1] if "-" in val else val
        if _HIDE.match(bare):
            continue
        out.append({"id": val, "label": label or val, "group": _group(m.start())})
    if out:
        _iface_cache = out
        fritzcaps.mark("capture", True)
        return out
    fritzcaps.mark("capture", False, "Mitschnitt-Seite der Fritzbox hat ein anderes Format (keine Schnittstellen gefunden).")
    return [{"error": fritzcaps.reason("capture"), "unavailable": True}]


# ---------------------------------------------------------------- Mitschnitt starten/stoppen
def _run(host: str, user: str, iface: str, label: str, seconds: int, filt: str = "") -> None:
    CAP_DIR.mkdir(parents=True, exist_ok=True)
    safe_if = iface.replace("/", "_").replace(":", "_")
    fname = f"capture_{safe_if}_{datetime.now():%Y%m%d_%H%M%S}.pcap"
    path = CAP_DIR / fname
    STATE.update(running=True, iface=iface, label=label, started=time.time(),
                 seconds=seconds, file=fname, bytes=0, error=None, done=None)
    base = ft._base(host)
    q = urllib.parse.quote(iface)
    try:
        sid = ft.get_sid(host, user, _pw())
        url = (base + "/cgi-bin/capture_notimeout?ifaceorminor=" + q + "&snaplen=1600&capture=Start&sid=" + sid)
        if filt:
            url += "&filter=" + urllib.parse.quote(filt)
        deadline = time.time() + max(2, min(seconds, 600))
        # timeout=3: read() wirft nach 3 s socket.timeout, wenn gerade keine Pakete kommen –
        # dann prüfen wir nur die Restzeit und lesen weiter.
        with urllib.request.urlopen(url, timeout=3) as r, open(path, "wb") as f:  # noqa: S310
            while time.time() < deadline and STATE["running"]:
                try:
                    chunk = r.read(16384)
                except socket.timeout:
                    continue
                if not chunk:
                    break
                f.write(chunk)
                STATE["bytes"] = STATE["bytes"] + len(chunk)
    except Exception as e:
        STATE["error"] = str(e)[:300]
    finally:
        try:
            ft._get(base + "/cgi-bin/capture_notimeout?ifaceorminor=" + q + "&capture=Stop&sid=" + sid, timeout=5)
        except Exception:
            pass
        STATE.update(running=False, done=time.time())


def start(iface: str, seconds: int = 30, filt: str = "") -> dict:
    global _thread
    if STATE["running"]:
        return {"ok": False, "error": "Es läuft bereits ein Mitschnitt."}
    if not iface:
        return {"ok": False, "error": "Bitte eine Schnittstelle wählen."}
    if fritzcaps.blocked("capture"):
        return {"ok": False, "error": fritzcaps.reason("capture")}
    label = iface
    if _iface_cache:
        label = next((i["label"] for i in _iface_cache if i["id"] == iface), label)
    host, user = _cfg()["host"], _cfg()["user"]
    _thread = threading.Thread(target=_run, args=(host, user, iface, label, int(seconds), filt or ""),
                               daemon=True, name="lananalyser-capture")
    _thread.start()
    return {"ok": True}


def stop() -> dict:
    STATE["seconds"] = 0  # verkürzt die Restzeit; _run prüft deadline
    STATE["running"] = False
    return {"ok": True}


def status() -> dict:
    s = dict(STATE)
    if s.get("started"):
        s["elapsed"] = int((s.get("done") or time.time()) - s["started"])
    return s


# ---------------------------------------------------------------- gespeicherte Mitschnitte
def list_captures() -> list[dict]:
    CAP_DIR.mkdir(parents=True, exist_ok=True)
    out = []
    for p in sorted(CAP_DIR.glob("*.pcap"), key=lambda p: p.stat().st_mtime, reverse=True):
        st = p.stat()
        out.append({"name": p.name, "bytes": st.st_size,
                    "time": datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%d %H:%M:%S")})
    return out


def capture_path(name: str):
    """Sicherer Pfad zu einer gespeicherten Mitschnitt-Datei (kein Verzeichniswechsel)."""
    name = os.path.basename(name)
    p = CAP_DIR / name
    return p if p.exists() and p.suffix == ".pcap" else None


def delete_capture(name: str) -> bool:
    p = capture_path(name)
    if p:
        p.unlink()
        return True
    return False


# ---------------------------------------------------------------- puristischer pcap-Leser
_PROTO = {1: "ICMP", 2: "IGMP", 6: "TCP", 17: "UDP", 41: "IPv6", 47: "GRE", 50: "ESP", 58: "ICMPv6"}
_PORTS = {53: "DNS", 80: "HTTP", 443: "HTTPS", 123: "NTP", 67: "DHCP", 68: "DHCP", 22: "SSH",
          21: "FTP", 25: "SMTP", 110: "POP3", 143: "IMAP", 993: "IMAPS", 995: "POP3S", 587: "SMTP",
          3389: "RDP", 5353: "mDNS", 1900: "SSDP", 161: "SNMP", 162: "SNMP", 445: "SMB",
          137: "NetBIOS", 138: "NetBIOS", 139: "NetBIOS", 554: "RTSP", 500: "IKE", 4500: "IKE",
          51820: "WireGuard", 853: "DoT", 1812: "RADIUS", 5060: "SIP", 8080: "HTTP", 8443: "HTTPS"}
# Magic -> (Byte-Reihenfolge, Nanosekunden?, Satzkopf-Länge)
#  a1b2c3d4 = Standard-pcap (µs, 16-Byte-Satzkopf)
#  a1b23c4d = Nanosekunden-pcap (ns, 16 Byte)
#  a1b2cd34 = "modified"/Kuznetsov-pcap – wie es die FRITZ!Box schreibt: µs, aber 24-Byte-Satzkopf
#             (16 Standard + 4 Byte ifindex + 2 Byte Protokoll + 1 Byte Pakettyp + 1 Byte Pad)
_MAGICS = {
    b"\xd4\xc3\xb2\xa1": ("<", False, 16), b"\xa1\xb2\xc3\xd4": (">", False, 16),  # Standard
    b"\x4d\x3c\xb2\xa1": ("<", True, 16),  b"\xa1\xb2\x3c\x4d": (">", True, 16),   # Nanosekunden
    b"\x34\xcd\xb2\xa1": ("<", False, 24), b"\xa1\xb2\xcd\x34": (">", False, 24),  # modified (FRITZ!Box)
}


def _ip4(b: bytes) -> str:
    return ".".join(str(x) for x in b)


def _ip6(b: bytes) -> str:
    parts = [f"{b[i] << 8 | b[i + 1]:x}" for i in range(0, 16, 2)]
    s = ":".join(parts)
    # längste Null-Folge zu :: kürzen (einfach gehalten)
    import re
    return re.sub(r"(^|:)(0:)+", "::", s, count=1).replace(":::", "::")


def _port(p: int) -> str:
    return _PORTS.get(p, "")


def _decode_ip(data: bytes, off: int, ethertype: int) -> dict:
    src = dst = ""
    proto_num = None
    l4 = None
    if ethertype == 0x0800 and len(data) >= off + 20:        # IPv4
        ihl = (data[off] & 0x0F) * 4
        proto_num = data[off + 9]
        src, dst = _ip4(data[off + 12:off + 16]), _ip4(data[off + 16:off + 20])
        l4 = off + ihl
    elif ethertype == 0x86DD and len(data) >= off + 40:      # IPv6
        proto_num = data[off + 6]
        src, dst = _ip6(data[off + 8:off + 24]), _ip6(data[off + 24:off + 40])
        l4 = off + 40
    else:
        return {"src": "", "dst": "", "proto": "0x%04x" % ethertype, "info": ""}

    proto = _PROTO.get(proto_num, "IP/%d" % proto_num)
    info = ""
    if proto_num in (6, 17) and l4 is not None and len(data) >= l4 + 4:
        sp = data[l4] << 8 | data[l4 + 1]
        dp = data[l4 + 2] << 8 | data[l4 + 3]
        app = _port(sp) or _port(dp)
        if proto_num == 6 and len(data) >= l4 + 14:          # TCP-Flags
            flags = data[l4 + 13]
            names = [n for bit, n in ((0x02, "SYN"), (0x10, "ACK"), (0x01, "FIN"),
                                      (0x04, "RST"), (0x08, "PSH"), (0x20, "URG")) if flags & bit]
            info = f"{sp} → {dp} [{', '.join(names)}]"
        else:
            info = f"{sp} → {dp}"
        if app:
            proto = app
    return {"src": src, "dst": dst, "proto": proto, "info": info}


def _decode(linktype: int, data: bytes) -> dict:
    try:
        if linktype == 1:                                    # Ethernet
            if len(data) < 14:
                return {"src": "", "dst": "", "proto": "?", "info": ""}
            et = data[12] << 8 | data[13]
            off = 14
            while et == 0x8100 and len(data) >= off + 4:     # VLAN
                et = data[off + 2] << 8 | data[off + 3]
                off += 4
            if et == 0x0806:                                 # ARP
                return {"src": _mac(data[6:12]), "dst": _mac(data[0:6]), "proto": "ARP", "info": "ARP"}
            if et == 0x8864 and len(data) >= off + 8:         # PPPoE-Session (z. B. DSL/Fiber-Internet)
                ppp = data[off + 6] << 8 | data[off + 7]      # PPP-Protokoll hinter dem 6-Byte-PPPoE-Kopf
                if ppp == 0x0021:                             # IPv4
                    return _decode_ip(data, off + 8, 0x0800)
                if ppp == 0x0057:                             # IPv6
                    return _decode_ip(data, off + 8, 0x86DD)
                return {"src": "", "dst": "", "proto": "PPPoE", "info": "PPP 0x%04x" % ppp}
            if et == 0x8863:                                  # PPPoE-Discovery (Verbindungsaufbau)
                return {"src": "", "dst": "", "proto": "PPPoE", "info": "Discovery"}
            return _decode_ip(data, off, et)
        if linktype in (101, 12):                            # Raw IPv4/IPv6
            ver = data[0] >> 4 if data else 0
            return _decode_ip(data, 0, 0x0800 if ver == 4 else 0x86DD)
        if linktype == 113 and len(data) >= 16:              # Linux SLL
            et = data[14] << 8 | data[15]
            return _decode_ip(data, 16, et)
    except Exception:
        pass
    return {"src": "", "dst": "", "proto": "?", "info": ""}


def _mac(b: bytes) -> str:
    return ":".join(f"{x:02X}" for x in b)


def parse_pcap(name: str, limit: int = 1000, offset: int = 0) -> dict:
    """Puristischer pcap-Leser: liefert Zeilen mit Nr./Zeit/Quelle/Ziel/Protokoll/Länge/Info."""
    p = capture_path(name)
    if not p:
        return {"error": "Datei nicht gefunden"}
    with open(p, "rb") as f:
        gh = f.read(24)
        if len(gh) < 24:
            return {"error": "Datei zu kurz / leer"}
        magic = gh[:4]
        if magic not in _MAGICS:
            return {"error": "kein pcap (Magic %s) – evtl. pcapng, bitte in Wireshark öffnen" % magic.hex()}
        endian, nano, rechdr_len = _MAGICS[magic]
        _, _, _, _, snap, linktype = struct.unpack(endian + "HHiIII", gh[4:24])
        rows = []
        total = 0
        t0 = None
        scan_cap = offset + limit
        while total < scan_cap + 1:
            rh = f.read(rechdr_len)                     # 16 (Standard/ns) oder 24 (modified/FRITZ!Box)
            if len(rh) < rechdr_len:
                break
            ts_sec, ts_frac, incl, orig = struct.unpack(endian + "IIII", rh[:16])
            data = f.read(incl)
            if len(data) < incl:
                break
            total += 1
            if total <= offset:
                continue
            if len(rows) >= limit:
                continue
            ts = ts_sec + (ts_frac / 1e9 if nano else ts_frac / 1e6)
            if t0 is None:
                t0 = ts
            d = _decode(linktype, data)
            rows.append({"no": total, "t": round(ts - t0, 6), **d, "len": orig})
        more = len(f.read(16)) == 16
    return {"rows": rows, "count": total, "more": more, "linktype": linktype, "snaplen": snap}

