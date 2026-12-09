"""Fritzbox-Internetauslastung.

Zwei Quellen:
- Gesamtverbindung über TR-064 (offiziell, stabil): aktuelle Up-/Download-Rate, Gesamtvolumen,
  Leitungsgeschwindigkeit, Status.
- Pro Gerät über die interne Fritzbox-Oberfläche (Login per Session-ID, data.lua). Die ist von AVM
  nicht dokumentiert und kann sich mit einem Update ändern – deshalb nur „best effort“ und gut geloggt.
"""
from __future__ import annotations

import hashlib
import json
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET


# ---------------------------------------------------------------- TR-064 (Gesamtverbindung)
def connection(host: str, user: str | None, password: str | None):
    from fritzconnection import FritzConnection

    return FritzConnection(address=host, user=user or None, password=password or None, timeout=10)


def _num(v):
    try:
        return int(v)
    except (TypeError, ValueError):
        return None


def total(fc) -> dict:
    """Aktuelle Raten (Bits/s) und Gesamtvolumen der Internetverbindung.

    Primär AVM-Aktion GetAddonInfos (Rate + 64-Bit-Zähler). Fehlt sie (manche Boxen, z. B.
    FRITZ!Box 5590 Fiber → „Invalid Action"), nutzen wir die Standard-IGD-Zähler
    GetTotalBytesReceived/Sent; die Rate rechnet dann internet.py aus der Differenz aus.
    """
    out: dict = {}
    try:
        a = fc.call_action("WANCommonInterfaceConfig1", "GetAddonInfos")
        out["down_bps"] = (_num(a.get("NewByteReceiveRate")) or 0) * 8
        out["up_bps"] = (_num(a.get("NewByteSendRate")) or 0) * 8
        out["total_recv"] = _num(a.get("NewX_AVM_DE_TotalBytesReceived64")) or _num(a.get("NewTotalBytesReceived"))
        out["total_sent"] = _num(a.get("NewX_AVM_DE_TotalBytesSent64")) or _num(a.get("NewTotalBytesSent"))
    except Exception as e:
        out["addon_error"] = str(e)[:150]
        # Fallback: weit verbreitete IGD-Standardaktionen (nur Zähler, Rate rechnen wir selbst).
        try:
            r = fc.call_action("WANCommonInterfaceConfig1", "GetTotalBytesReceived")
            s = fc.call_action("WANCommonInterfaceConfig1", "GetTotalBytesSent")
            out["total_recv"] = _num(r.get("NewTotalBytesReceived"))
            out["total_sent"] = _num(s.get("NewTotalBytesSent"))
            out["counters_32bit"] = True  # können bei ~4 GB überlaufen und beim Neustart der Box zurückspringen
        except Exception as e2:
            out["error"] = f"Verbrauch nicht lesbar: {str(e2)[:150]}"
    try:
        c = fc.call_action("WANCommonInterfaceConfig1", "GetCommonLinkProperties")
        out["down_max"] = _num(c.get("NewLayer1DownstreamMaxBitRate"))
        out["up_max"] = _num(c.get("NewLayer1UpstreamMaxBitRate"))
        out["link"] = c.get("NewPhysicalLinkStatus")
    except Exception:
        pass
    return out


# ---------------------------------------------------------------- Interne Oberfläche (pro Gerät)
def _base(host: str) -> str:
    host = (host or "fritz.box").strip()
    if host.startswith("http"):
        return host.rstrip("/")
    return "http://" + host.rstrip("/")


def _get(url: str, data: bytes | None = None, timeout: int = 10) -> str:
    req = urllib.request.Request(url, data=data)
    with urllib.request.urlopen(req, timeout=timeout) as r:  # noqa: S310 (nur lokales Heimnetz)
        return r.read().decode("utf-8", "replace")


def get_sid(host: str, user: str | None, password: str) -> str:
    """Session-ID holen (PBKDF2 ab FRITZ!OS 7.24, sonst MD5). Wirft bei Fehlanmeldung."""
    base = _base(host)
    xml = _get(base + "/login_sid.lua?version=2")
    root = ET.fromstring(xml)
    sid = (root.findtext("SID") or "").strip()
    if sid and sid != "0000000000000000":
        return sid
    challenge = (root.findtext("Challenge") or "").strip()
    if challenge.startswith("2$"):
        _, i1, s1, i2, s2 = challenge.split("$")
        h1 = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), bytes.fromhex(s1), int(i1))
        h2 = hashlib.pbkdf2_hmac("sha256", h1, bytes.fromhex(s2), int(i2))
        response = s2 + "$" + h2.hex()
    else:
        text = f"{challenge}-{password}"
        enc = "".join(c if ord(c) <= 255 else "." for c in text).encode("utf-16-le")
        response = challenge + "-" + hashlib.md5(enc).hexdigest()  # noqa: S324 (von AVM so vorgegeben)
    body = urllib.parse.urlencode({"username": user or "", "response": response}).encode()
    xml = _get(base + "/login_sid.lua?version=2", data=body)
    sid = (ET.fromstring(xml).findtext("SID") or "").strip()
    if not sid or sid == "0000000000000000":
        raise RuntimeError("Fritzbox-Anmeldung fehlgeschlagen (Benutzer/Passwort prüfen)")
    return sid


def data_lua(host: str, sid: str, page: str, extra: dict | None = None) -> dict:
    base = _base(host)
    params = {"sid": sid, "page": page, "lang": "de", "xhr": "1", "no_sidrenew": ""}
    params.update(extra or {})
    txt = _get(base + "/data.lua", data=urllib.parse.urlencode(params).encode())
    return json.loads(txt)


def data_lua_text(host: str, sid: str, page: str, extra: dict | None = None) -> str:
    """Wie data_lua, aber als Rohtext (manche Seiten – z. B. der Paketmitschnitt – liefern HTML statt JSON)."""
    base = _base(host)
    params = {"sid": sid, "page": page, "xhr": "1", "lang": "de"}
    params.update(extra or {})
    return _get(base + "/data.lua", data=urllib.parse.urlencode(params).encode())


def rest_get(host: str, sid: str, path: str, timeout: int = 10) -> dict:
    """GET auf die neue REST-Schnittstelle der aktuellen FRITZ!OS-Oberfläche (ab 8.x).
    Anmeldung über den Header `Authorization: AVM-SID <sid>` (so wie die WebGUI selbst)."""
    url = _base(host) + "/api/v0/" + path.lstrip("/")
    req = urllib.request.Request(url, headers={
        "Authorization": "AVM-SID " + sid,
        "Client-Name": "WebGUI",
        "Accept": "*/*",
    })
    with urllib.request.urlopen(req, timeout=timeout) as r:  # noqa: S310 (nur lokales Heimnetz)
        return json.loads(r.read().decode("utf-8", "replace"))


def _str(v):
    """Nur echte Strings/Zahlen als Text zulassen (die Fritzbox liefert IPs manchmal als Objekt)."""
    return v if isinstance(v, str) else (str(v) if isinstance(v, (int, float)) else None)


def _walk_devices(obj, out: list, path: str = "") -> None:
    """Sucht im JSON nach Einträgen, die wie Geräte mit aktueller Rate aussehen."""
    if isinstance(obj, dict):
        name = _str(obj.get("name") or obj.get("devname") or obj.get("dispname"))
        # Die WAN-/Internet-Verbindung selbst ist kein Gerät (hat Provider/WAN-Port/Shaping).
        is_wan = any(k in obj for k in ("provider", "ethernet_port_name", "shapedrate", "provider_id")) or name == "internet"
        # verschiedene Feldnamen über FRITZ!OS-Versionen hinweg
        dn = obj.get("ds_bps_curr") or obj.get("ds_current_bps") or obj.get("downstream") or obj.get("ds")
        up = obj.get("us_bps_curr") or obj.get("us_current_bps") or obj.get("upstream") or obj.get("us")
        dr, ur = _rate(dn), _rate(up)
        if name and not is_wan and (dr is not None or ur is not None):
            out.append({"name": name, "ip": _str(obj.get("ipv4") or obj.get("ip")),
                        "down_bps": dr or 0, "up_bps": ur or 0, "_keys": sorted(obj.keys())})
        for k, v in obj.items():
            _walk_devices(v, out, path + "/" + str(k))
    elif isinstance(obj, list):
        for v in obj:
            _walk_devices(v, out, path)


def _rate(v):
    if isinstance(v, list) and v:
        v = v[0]
    return _num(v)


# ---------------------------------------------------------------- Diagnose (einmalig)
# Kandidaten-Seiten der internen Oberfläche, die Pro-Gerät-/Verbrauchsdaten enthalten könnten.
PROBE_PAGES = [
    "netMoni", "netCnt", "net", "netDev", "homeNet", "usage", "energy",
    "netSet", "trafficprio", "dslOv", "docOv", "overview",
]


# REST-Pfade der neuen Oberfläche (Online-Monitor + mögliche Geräte-Namen-Quellen).
PROBE_REST = [
    "monitor/online", "monitor/online/0", "monitor/online/1", "monitor/online/2",
    "monitor/online/3", "monitor/online/4", "monitor/online/5",
    "network/landevices", "homenetwork/landevices", "landevice", "network/hosts",
]


def probe(host: str, user: str | None, password: str, outdir) -> dict:
    """Einmalig mehrere Quellen der Fritzbox abgreifen und als JSON ablegen – nur zur Analyse,
    damit der Pro-Gerät-Parser exakt auf diese FRITZ!OS-Version eingestellt werden kann."""
    import os

    os.makedirs(outdir, exist_ok=True)
    sid = get_sid(host, user, password)
    results: dict = {}
    for page in PROBE_PAGES:
        try:
            raw = data_lua(host, sid, page)
            with open(os.path.join(outdir, "page_" + page + ".json"), "w", encoding="utf-8") as f:
                json.dump(raw, f, ensure_ascii=False, indent=1)
            results["page:" + page] = "ok"
        except Exception as e:
            results["page:" + page] = str(e)[:150]
    for path in PROBE_REST:
        try:
            raw = rest_get(host, sid, path)
            safe = path.replace("/", "_")
            with open(os.path.join(outdir, "rest_" + safe + ".json"), "w", encoding="utf-8") as f:
                json.dump(raw, f, ensure_ascii=False, indent=1)
            results["rest:" + path] = "ok"
        except Exception as e:
            results["rest:" + path] = str(e)[:150]
    with open(os.path.join(outdir, "_index.json"), "w", encoding="utf-8") as f:
        json.dump(results, f, ensure_ascii=False, indent=1)
    return results


def _mac_from_uid(uid: str) -> str | None:
    """REST-Kennung 'macb42e9992a72f' -> MAC 'B4:2E:99:92:A7:2F'. Platzhalter (…0000/…0001) -> None."""
    if not uid or not uid.startswith("mac"):
        return None
    hx = uid[3:]
    if len(hx) != 12 or not all(c in "0123456789abcdefABCDEF" for c in hx):
        return None
    if hx in ("000000000000", "000000000001"):
        return None
    return ":".join(hx[i:i + 2] for i in range(0, 12, 2)).upper()


def _last_sample(arr) -> float:
    """Letzter (= aktuellster) Zahlenwert einer Messreihe."""
    if isinstance(arr, list):
        for v in reversed(arr):
            if isinstance(v, (int, float)):
                return float(v)
    return 0.0


# ---------------------------------------------------------------- Diagnose Paketmitschnitt
_IFACE_RE = __import__("re").compile(r'(?:ifaceorminor|value)\s*=\s*"([0-9]+-[0-9]+|[A-Za-z0-9_.\-]+)"')


def probe_capture(host: str, user: str | None, password: str, outdir) -> dict:
    """Einmalig herausfinden, wie die Box den Paketmitschnitt anbietet: die klassische
    Mitschnitt-Seite (data.lua?page=cap, enthält Schnittstellen + cgi-bin-Formular) abgreifen und
    den Mitschnitt über cgi-bin/capture_notimeout kurz testen (pcap-Magic prüfen)."""
    import os
    import re
    import socket

    os.makedirs(outdir, exist_ok=True)
    sid = get_sid(host, user, password)
    base = _base(host)
    res: dict = {}

    # 1) Mitschnitt-Seite als Rohtext – WICHTIG: POST (data_lua_text), liefert HTML mit Schnittstellen.
    raw = ""
    try:
        raw = data_lua_text(host, sid, "cap")
        with open(os.path.join(outdir, "cap_raw.html"), "w", encoding="utf-8") as f:
            f.write(raw)
        res["cap_raw"] = f"{len(raw)}B"
    except Exception as e:
        res["cap_raw_err"] = str(e)[:150]

    # 2) Schnittstellen-Kennungen heraussuchen
    ifaces = []
    for m in _IFACE_RE.findall(raw):
        if m not in ifaces and m not in ("Start", "Stop", "de", "1"):
            ifaces.append(m)
    res["ifaces_found"] = ifaces[:15]

    # 3) Mitschnitt kurz testen: Start -> ein paar Bytes lesen (pcap-Magic) -> Stop
    test = (ifaces or ["1-0", "2-0", "3-0", "1", "2", "3"])[:4]
    for iface in test:
        q = urllib.parse.quote(str(iface))
        try:
            url = (base + "/cgi-bin/capture_notimeout?ifaceorminor=" + q
                   + "&snaplen=1600&capture=Start&sid=" + sid)
            with urllib.request.urlopen(url, timeout=4) as r:  # noqa: S310
                head = r.read(32)
            magic = head[:4].hex()
            is_pcap = magic in ("d4c3b2a1", "a1b2c3d4", "0a0d0d0a")  # pcap LE/BE bzw. pcapng
            res["cgi:" + str(iface)] = f"{len(head)}B magic={magic} pcap={is_pcap}"
        except socket.timeout:
            res["cgi:" + str(iface)] = "timeout (Verbindung ok, evtl. keine Pakete)"
        except Exception as e:
            res["cgi:" + str(iface)] = str(e)[:150]
        finally:
            try:
                _get(base + "/cgi-bin/capture_notimeout?ifaceorminor=" + q + "&capture=Stop&sid=" + sid, timeout=4)
            except Exception:
                pass

    with open(os.path.join(outdir, "_index2.json"), "w", encoding="utf-8") as f:
        json.dump(res, f, ensure_ascii=False, indent=1)
    return res


def per_device(host: str, user: str | None, password: str, sid: str | None = None) -> dict:
    """Aktuelle Up-/Download-Rate pro Gerät über die neue REST-Oberfläche (/api/v0/monitor/online/0).

    Je Gerät liefert die Box eine Messreihe (alle 5 s, Werte in Byte/s). Wir nehmen den letzten Wert
    als aktuelle Rate (×8 = Bit/s). Das Gerät ist über seine MAC (Feld UID, 'mac…') identifizierbar.
    `sid` kann wiederverwendet werden; bei abgelaufener Sitzung melden wir uns einmal neu an.
    Rückgabe enthält auch die (ggf. neue) sid zur Wiederverwendung.
    """
    def _fetch(_sid: str) -> dict:
        return rest_get(host, _sid, "monitor/online/0")

    if not sid:
        sid = get_sid(host, user, password)
    try:
        data = _fetch(sid)
    except urllib.error.HTTPError as e:
        if e.code in (400, 401, 403):           # Sitzung abgelaufen -> neu anmelden
            sid = get_sid(host, user, password)
            data = _fetch(sid)
        else:
            raise

    devices = []
    for dev in data.get("devices", []):
        typ = dev.get("type")                    # 'device' = echtes Gerät, 'other' = Sonstiger, 'own' = Box/Gesamt
        mac = _mac_from_uid(dev.get("UID") or "")
        devices.append({
            "landevice": dev.get("landeviceUid") or "",
            "mac": mac,
            "type": typ,
            "down_bps": int(_last_sample(dev.get("downstream")) * 8),
            "up_bps": int(_last_sample(dev.get("upstream")) * 8),
        })
    note = f"{sum(1 for d in devices if d['type'] == 'device')} Geräte über REST (monitor/online)"
    return {"devices": devices, "sid": sid, "note": note,
            "sampleInterval": data.get("sampleInterval"), "lastSampleTime": data.get("lastSampleTime")}
