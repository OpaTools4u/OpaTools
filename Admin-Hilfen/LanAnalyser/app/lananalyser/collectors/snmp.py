"""Schlanker SNMP-v2c-Client (nur GET/GETNEXT/GETBULK, also nur lesend) ohne Fremdbibliothek.

Darauf aufbauend: Abfragen für Switches/Router (System, Ports, VLANs, MAC-Tabellen, LLDP, Routing,
Auslastung) und Drucker (Verbrauchsmaterial, Seitenzähler, Schächte, Störungen).
"""
from __future__ import annotations

import asyncio
import ipaddress
import random

# ------------------------------------------------------------------ BER-Kodierung
def _len(n: int) -> bytes:
    if n < 0x80:
        return bytes([n])
    b = n.to_bytes((n.bit_length() + 7) // 8, "big")
    return bytes([0x80 | len(b)]) + b


def _tlv(tag: int, val: bytes) -> bytes:
    return bytes([tag]) + _len(len(val)) + val


def _int(v: int) -> bytes:
    return _tlv(0x02, v.to_bytes(max(1, (v.bit_length() + 8) // 8), "big", signed=True))


def _oid(oid: str) -> bytes:
    parts = [int(x) for x in oid.strip(".").split(".")]
    out = bytearray([40 * parts[0] + parts[1]])
    for p in parts[2:]:
        enc = [p & 0x7F]
        p >>= 7
        while p:
            enc.append(0x80 | (p & 0x7F))
            p >>= 7
        out += bytes(reversed(enc))
    return _tlv(0x06, bytes(out))


def _read(data: bytes, pos: int) -> tuple[int, bytes, int]:
    tag = data[pos]
    ln = data[pos + 1]
    pos += 2
    if ln & 0x80:
        k = ln & 0x7F
        ln = int.from_bytes(data[pos:pos + k], "big")
        pos += k
    return tag, data[pos:pos + ln], pos + ln


def _dec_oid(b: bytes) -> str:
    parts = [b[0] // 40, b[0] % 40]
    v = 0
    for c in b[1:]:
        v = (v << 7) | (c & 0x7F)
        if not c & 0x80:
            parts.append(v)
            v = 0
    return ".".join(map(str, parts))


END = object()  # noSuchObject / noSuchInstance / endOfMibView


def _dec_val(tag: int, b: bytes):
    if tag == 0x02:
        return int.from_bytes(b, "big", signed=True) if b else 0
    if tag in (0x41, 0x42, 0x43, 0x46):  # Counter32, Gauge32, TimeTicks, Counter64
        return int.from_bytes(b, "big") if b else 0
    if tag == 0x04:
        return b
    if tag == 0x06:
        return _dec_oid(b)
    if tag == 0x40:
        return ".".join(str(x) for x in b)
    if tag in (0x80, 0x81, 0x82):
        return END
    return None


def _request(pdu_tag: int, community: str, reqid: int, oids: list[str], a: int = 0, b: int = 0) -> bytes:
    varbinds = b"".join(_tlv(0x30, _oid(o) + b"\x05\x00") for o in oids)
    pdu = _tlv(pdu_tag, _int(reqid) + _int(a) + _int(b) + _tlv(0x30, varbinds))
    return _tlv(0x30, _int(1) + _tlv(0x04, community.encode()) + pdu)


def _parse(data: bytes) -> tuple[int, int, list[tuple[str, object]]]:
    _, msg, _ = _read(data, 0)
    _, _, p = _read(msg, 0)          # version
    _, _, p = _read(msg, p)          # community
    _, pdu, _ = _read(msg, p)
    _, rid, p = _read(pdu, 0)
    _, err, p = _read(pdu, p)
    _, _, p = _read(pdu, p)
    _, vbs, _ = _read(pdu, p)
    out, q = [], 0
    while q < len(vbs):
        _, vb, q = _read(vbs, q)
        _, oid, r = _read(vb, 0)
        tag, val, _ = _read(vb, r)
        out.append((_dec_oid(oid), _dec_val(tag, val)))
    return int.from_bytes(rid, "big", signed=True), int.from_bytes(err, "big"), out


class _Proto(asyncio.DatagramProtocol):
    def __init__(self):
        self.waiting: dict[int, asyncio.Future] = {}

    def datagram_received(self, data, addr):
        try:
            rid, err, vbs = _parse(data)
        except Exception:
            return
        fut = self.waiting.pop(rid, None)
        if fut and not fut.done():
            fut.set_result((err, vbs))

    def error_received(self, exc):
        pass


class Session:
    """Eine SNMP-Sitzung zu einem Gerät."""

    def __init__(self, ip: str, community: str, timeout: float = 1.5, retries: int = 1):
        self.ip, self.community, self.timeout, self.retries = ip, community, timeout, retries
        self.transport = None
        self.proto: _Proto | None = None
        self.bulk: bool | None = None   # None = noch unbekannt, True = GETBULK geht, False = nur GETNEXT
        self.timeouts = 0

    async def __aenter__(self):
        loop = asyncio.get_running_loop()
        self.transport, self.proto = await loop.create_datagram_endpoint(_Proto, remote_addr=(self.ip, 161))
        return self

    async def __aexit__(self, *exc):
        if self.transport:
            self.transport.close()

    async def _send(self, tag: int, oids: list[str], a=0, b=0):
        for _ in range(self.retries + 1):
            rid = random.randint(1, 2**31 - 1)
            fut = asyncio.get_running_loop().create_future()
            self.proto.waiting[rid] = fut
            self.transport.sendto(_request(tag, self.community, rid, oids, a, b))
            try:
                return await asyncio.wait_for(fut, self.timeout)
            except asyncio.TimeoutError:
                self.proto.waiting.pop(rid, None)
        raise TimeoutError(f"SNMP: keine Antwort von {self.ip}")

    async def get(self, oids: list[str]) -> dict[str, object]:
        err, vbs = await self._send(0xA0, oids)
        return {o: v for o, v in vbs if v is not END and v is not None}

    async def walk(self, base: str, limit: int = 4000) -> list[tuple[str, object]]:
        """Alle Werte unterhalb von base. GETBULK; antwortet ein Gerät darauf nicht (manche Drucker),
        wird für den Rest der Sitzung auf GETNEXT umgestellt."""
        base = base.strip(".")
        try:
            return await self._walk(base, limit)
        except TimeoutError:
            if self.bulk is not None:
                raise
            self.bulk = False         # erster Walk der Sitzung ohne Antwort: GETNEXT versuchen
            return await self._walk(base, limit)

    async def _walk(self, base: str, limit: int) -> list[tuple[str, object]]:
        cur, out = base, []
        while len(out) < limit:
            if self.bulk is False:
                err, vbs = await self._send(0xA1, [cur])
            else:
                err, vbs = await self._send(0xA5, [cur], 0, 10)
                self.bulk = True
            if err or not vbs:
                break
            done = False
            for oid, val in vbs:
                if val is END or not (oid == base or oid.startswith(base + ".")):
                    done = True
                    break
                out.append((oid, val))
                cur = oid
            if done:
                break
        return out


def _s(v) -> str | None:
    if isinstance(v, bytes):
        try:
            t = v.decode("utf-8").strip("\x00").strip()
        except UnicodeDecodeError:
            t = v.decode("latin-1").strip("\x00").strip()
        return t or None
    return None if v is None else str(v)


def _mac(v) -> str | None:
    if isinstance(v, bytes) and len(v) == 6 and any(v):
        return ":".join(f"{x:02X}" for x in v)
    return None


def _idx(oid: str, base: str) -> str:
    return oid[len(base) + 1:]


# ------------------------------------------------------------------ OIDs
SYS = {"descr": "1.3.6.1.2.1.1.1.0", "objectid": "1.3.6.1.2.1.1.2.0", "uptime": "1.3.6.1.2.1.1.3.0",
       "contact": "1.3.6.1.2.1.1.4.0", "name": "1.3.6.1.2.1.1.5.0", "location": "1.3.6.1.2.1.1.6.0"}
IF_DESCR, IF_TYPE, IF_SPEED, IF_MAC, IF_OPER = ("1.3.6.1.2.1.2.2.1.2", "1.3.6.1.2.1.2.2.1.3", "1.3.6.1.2.1.2.2.1.5",
                                                 "1.3.6.1.2.1.2.2.1.6", "1.3.6.1.2.1.2.2.1.8")
IF_NAME, IF_HSPEED, IF_ALIAS = "1.3.6.1.2.1.31.1.1.1.1", "1.3.6.1.2.1.31.1.1.1.15", "1.3.6.1.2.1.31.1.1.1.18"
BRIDGE_PORT_IF = "1.3.6.1.2.1.17.1.4.1.2"
FDB_PORT = "1.3.6.1.2.1.17.4.3.1.2"
QFDB_PORT = "1.3.6.1.2.1.17.7.1.2.2.1.2"
VLAN_NAME = "1.3.6.1.2.1.17.7.1.4.3.1.1"
PVID = "1.3.6.1.2.1.17.7.1.4.5.1.1"
LLDP_REM_CHASSIS, LLDP_REM_PORT, LLDP_REM_PORTDESC, LLDP_REM_SYSNAME = (
    "1.0.8802.1.1.2.1.4.1.1.5", "1.0.8802.1.1.2.1.4.1.1.7", "1.0.8802.1.1.2.1.4.1.1.8", "1.0.8802.1.1.2.1.4.1.1.9")
LLDP_LOC_PORTDESC = "1.0.8802.1.1.2.1.3.7.1.4"
ROUTE_DEST, ROUTE_IF, ROUTE_HOP, ROUTE_MASK, ROUTE_PROTO = ("1.3.6.1.2.1.4.21.1.1", "1.3.6.1.2.1.4.21.1.2",
                                                            "1.3.6.1.2.1.4.21.1.7", "1.3.6.1.2.1.4.21.1.11",
                                                            "1.3.6.1.2.1.4.21.1.9")
IP_ADDR_IF, IP_ADDR_MASK = "1.3.6.1.2.1.4.20.1.2", "1.3.6.1.2.1.4.20.1.3"
HR_CPU = "1.3.6.1.2.1.25.3.3.1.2"
HR_STOR_TYPE, HR_STOR_DESCR, HR_STOR_UNIT, HR_STOR_SIZE, HR_STOR_USED = (
    "1.3.6.1.2.1.25.2.3.1.2", "1.3.6.1.2.1.25.2.3.1.3", "1.3.6.1.2.1.25.2.3.1.4", "1.3.6.1.2.1.25.2.3.1.5", "1.3.6.1.2.1.25.2.3.1.6")
ENT_DESCR, ENT_CLASS, ENT_FW, ENT_SW, ENT_SERIAL, ENT_MODEL = (
    "1.3.6.1.2.1.47.1.1.1.1.2", "1.3.6.1.2.1.47.1.1.1.1.5", "1.3.6.1.2.1.47.1.1.1.1.9",
    "1.3.6.1.2.1.47.1.1.1.1.10", "1.3.6.1.2.1.47.1.1.1.1.11", "1.3.6.1.2.1.47.1.1.1.1.13")
# Drucker (Printer-MIB, Host-Resources)
PRT_SUP_DESCR, PRT_SUP_UNIT, PRT_SUP_MAX, PRT_SUP_LEVEL, PRT_SUP_TYPE = (
    "1.3.6.1.2.1.43.11.1.1.6", "1.3.6.1.2.1.43.11.1.1.7", "1.3.6.1.2.1.43.11.1.1.8",
    "1.3.6.1.2.1.43.11.1.1.9", "1.3.6.1.2.1.43.11.1.1.5")
PRT_COLORANT = "1.3.6.1.2.1.43.12.1.1.4"
PRT_SUP_COLOR_IDX = "1.3.6.1.2.1.43.11.1.1.3"
PRT_LIFECOUNT = "1.3.6.1.2.1.43.10.2.1.4"
PRT_INPUT_NAME, PRT_INPUT_DESCR, PRT_INPUT_MAX, PRT_INPUT_LEVEL, PRT_INPUT_MEDIA = (
    "1.3.6.1.2.1.43.8.2.1.13", "1.3.6.1.2.1.43.8.2.1.18", "1.3.6.1.2.1.43.8.2.1.9",
    "1.3.6.1.2.1.43.8.2.1.10", "1.3.6.1.2.1.43.8.2.1.12")
PRT_SERIAL = "1.3.6.1.2.1.43.5.1.1.17.1"
PRT_ALERT_DESCR = "1.3.6.1.2.1.43.18.1.1.8"
HR_DEV_DESCR = "1.3.6.1.2.1.25.3.2.1.3"
HR_PRT_ERR = "1.3.6.1.2.1.25.3.5.1.2"
PRT_DISPLAY = "1.3.6.1.2.1.43.16.5.1.2"

# hrPrinterDetectedErrorState: Bit 0 = MSB des ersten Bytes
PRINTER_ERRORS = ["Papier fast leer", "Kein Papier", "Toner/Tinte fast leer", "Kein Toner/keine Tinte", "Klappe offen",
                  "Papierstau", "Offline", "Wartung angefordert", "Ausgabefach fast voll", "Ausgabefach voll",
                  "Eingabefach fehlt", "Ausgabefach fehlt", "Verbrauchsmaterial fehlt", "Wartung bald fällig",
                  "Überfüllt", "Service nötig"]

ENTERPRISES = {9: "Cisco", 11: "HP", 2636: "Juniper", 4526: "Netgear", 11863: "TP-Link", 890: "Zyxel", 41112: "Ubiquiti",
               14988: "MikroTik", 6876: "VMware", 1248: "Epson", 2435: "Brother", 1602: "Canon", 1347: "Kyocera",
               2001: "OKI", 367: "Ricoh", 253: "Xerox", 641: "Lexmark", 6574: "Synology", 24681: "QNAP", 311: "Microsoft",
               8072: "Net-SNMP (Linux)", 4413: "Broadcom", 25506: "H3C", 2011: "Huawei", 3955: "Linksys", 171: "D-Link"}


async def probe(ip: str, communities: list[str], timeout: float = 1.2) -> tuple[str, dict] | None:
    """Findet die passende Community. Liefert (community, system) oder None."""
    for c in communities:
        try:
            async with Session(ip, c, timeout=timeout, retries=0) as s:
                r = await s.get(list(SYS.values()))
            if r:
                return c, {k: (_s(r.get(o)) if k != "uptime" else r.get(o)) for k, o in SYS.items()}
        except (TimeoutError, OSError):
            continue
    return None


async def _table(s: Session, base: str) -> dict[str, object]:
    if s.timeouts >= 3:               # Gerät antwortet nicht mehr: restliche Tabellen nicht abwarten
        return {}
    try:
        res = {_idx(o, base): v for o, v in await s.walk(base)}
        s.timeouts = 0
        return res
    except TimeoutError:
        s.timeouts += 1
        return {}


async def collect(ip: str, community: str, system: dict) -> dict:
    """Liest alles Relevante aus einem Gerät. Fehlende Tabellen werden einfach übersprungen."""
    out: dict = {"system": dict(system)}
    oid = system.get("objectid") or ""
    if oid.startswith("1.3.6.1.4.1."):
        ent = int(oid.split(".")[6])
        out["system"]["vendor"] = ENTERPRISES.get(ent, f"Enterprise {ent}")
    if isinstance(system.get("uptime"), int):
        out["system"]["uptime_s"] = system["uptime"] // 100
    async with Session(ip, community, timeout=2.0, retries=1) as s:
        # Hardware-Inventar (Entity-MIB)
        ent_cls = await _table(s, ENT_CLASS)
        if ent_cls:
            serial, model, fw, sw, descr = [await _table(s, x) for x in (ENT_SERIAL, ENT_MODEL, ENT_FW, ENT_SW, ENT_DESCR)]
            # erste Komponente der Klasse "chassis" (3), sonst die erste mit Seriennummer
            idx = next((i for i, c in ent_cls.items() if c == 3), None) or next((i for i in serial if _s(serial[i])), None)
            if idx:
                out["entity"] = {"serial": _s(serial.get(idx)), "model": _s(model.get(idx)), "firmware": _s(fw.get(idx)),
                                 "software": _s(sw.get(idx)), "descr": _s(descr.get(idx))}

        # Interfaces
        names, descr, types, speed, hspeed, oper, alias, macs = [await _table(s, x) for x in
                                                                  (IF_NAME, IF_DESCR, IF_TYPE, IF_SPEED, IF_HSPEED, IF_OPER, IF_ALIAS, IF_MAC)]
        ifs = {}
        for i in descr:
            sp = hspeed.get(i) or ((speed.get(i) or 0) // 1_000_000)
            ifs[i] = {"index": int(i), "name": _s(names.get(i)) or _s(descr.get(i)), "descr": _s(descr.get(i)),
                      "type": types.get(i), "speed_mbit": sp or None, "up": oper.get(i) == 1,
                      "alias": _s(alias.get(i)), "mac": _mac(macs.get(i))}
        out["interfaces"] = sorted(ifs.values(), key=lambda x: x["index"])
        out["own_macs"] = sorted({x["mac"] for x in ifs.values() if x["mac"]})

        # IP-Adressen und Routing
        ipif, ipmask = await _table(s, IP_ADDR_IF), await _table(s, IP_ADDR_MASK)
        out["ip_addresses"] = [{"ip": a, "mask": _s(ipmask.get(a)) if isinstance(ipmask.get(a), bytes) else ipmask.get(a),
                                "if": ifs.get(str(ifidx), {}).get("name")} for a, ifidx in ipif.items()]
        rdest = await _table(s, ROUTE_DEST)
        if rdest:
            rif, rhop, rmask, rproto = [await _table(s, x) for x in (ROUTE_IF, ROUTE_HOP, ROUTE_MASK, ROUTE_PROTO)]
            protos = {1: "andere", 2: "lokal", 3: "statisch", 8: "RIP", 13: "OSPF", 14: "BGP"}
            routes = []
            for k, d in rdest.items():
                try:
                    pfx = ipaddress.IPv4Network(f"{d}/{rmask.get(k)}", strict=False).prefixlen
                except Exception:
                    pfx = None
                routes.append({"dest": f"{d}/{pfx}" if pfx is not None else d, "next_hop": rhop.get(k),
                               "if": ifs.get(str(rif.get(k)), {}).get("name"), "proto": protos.get(rproto.get(k), rproto.get(k))})
            out["routes"] = routes[:300]

        # Bridge: Bridge-Port -> ifIndex, MAC-Tabelle (Q-BRIDGE bevorzugt, sonst BRIDGE-MIB)
        bp_if = {k: v for k, v in (await _table(s, BRIDGE_PORT_IF)).items()}
        fdb: dict[str, dict] = {}
        q = await _table(s, QFDB_PORT)
        for k, port in q.items():
            parts = k.split(".")
            if len(parts) != 7 or not port:
                continue
            mac = ":".join(f"{int(x):02X}" for x in parts[1:])
            fdb[mac] = {"bridge_port": port, "vlan": int(parts[0])}
        if not fdb:
            for k, port in (await _table(s, FDB_PORT)).items():
                parts = k.split(".")
                if len(parts) == 6 and port:
                    fdb[":".join(f"{int(x):02X}" for x in parts)] = {"bridge_port": port, "vlan": None}
        for mac, e in fdb.items():
            ifidx = bp_if.get(str(e["bridge_port"]), e["bridge_port"])
            e["if_index"] = ifidx
            e["port"] = ifs.get(str(ifidx), {}).get("name") or f"Port {e['bridge_port']}"
        out["fdb"] = fdb

        # VLANs
        vnames, pvid = await _table(s, VLAN_NAME), await _table(s, PVID)
        if vnames:
            out["vlans"] = [{"id": int(k), "name": _s(v)} for k, v in sorted(vnames.items(), key=lambda x: int(x[0]))]
        if pvid:
            out["pvid"] = {ifs.get(str(bp_if.get(k, k)), {}).get("name") or f"Port {k}": v for k, v in pvid.items()}

        # LLDP-Nachbarn
        sysn = await _table(s, LLDP_REM_SYSNAME)
        if sysn:
            rport, rpdesc, rchassis, lpdesc = [await _table(s, x) for x in
                                               (LLDP_REM_PORT, LLDP_REM_PORTDESC, LLDP_REM_CHASSIS, LLDP_LOC_PORTDESC)]
            nb = []
            for k, name in sysn.items():
                parts = k.split(".")
                local = parts[1] if len(parts) >= 3 else None
                nb.append({"local_port": _s(lpdesc.get(local)) or (ifs.get(local, {}).get("name") if local else None) or local,
                           "remote_name": _s(name), "remote_port": _s(rpdesc.get(k)) or _s(rport.get(k)) or _mac(rport.get(k)),
                           "remote_chassis": _mac(rchassis.get(k)) or _s(rchassis.get(k))})
            out["lldp"] = nb

        # Auslastung (Host-Resources, wenn vorhanden)
        cpu = await _table(s, HR_CPU)
        if cpu:
            vals = [v for v in cpu.values() if isinstance(v, int)]
            out["cpu_percent"] = round(sum(vals) / len(vals)) if vals else None
        stype = await _table(s, HR_STOR_TYPE)
        if stype:
            sdescr, sunit, ssize, sused = [await _table(s, x) for x in (HR_STOR_DESCR, HR_STOR_UNIT, HR_STOR_SIZE, HR_STOR_USED)]
            ram = next((k for k, t in stype.items() if t == "1.3.6.1.2.1.25.2.1.2"), None)  # hrStorageRam
            if ram and ssize.get(ram):
                unit = sunit.get(ram) or 1
                out["ram"] = {"total_mb": round(ssize[ram] * unit / 2**20), "used_mb": round((sused.get(ram) or 0) * unit / 2**20)}

        # Drucker
        sup = await _table(s, PRT_SUP_DESCR)
        if sup:
            out["printer"] = await _printer(s, sup)
    return out


async def _printer(s: Session, sup_descr: dict) -> dict:
    sup_max, sup_level, sup_cidx = [await _table(s, x) for x in (PRT_SUP_MAX, PRT_SUP_LEVEL, PRT_SUP_COLOR_IDX)]
    colorants = await _table(s, PRT_COLORANT)
    supplies = []
    for k, d in sup_descr.items():
        mx, lv = sup_max.get(k), sup_level.get(k)
        pct = None
        if isinstance(mx, int) and isinstance(lv, int) and mx > 0 and lv >= 0:
            pct = round(100 * lv / mx)
        elif lv == -3:
            pct = "ok"        # "mindestens ein Rest vorhanden", ohne genaue Angabe
        col = None
        ci = sup_cidx.get(k)
        if ci:
            col = _s(colorants.get(f"{k.split('.')[0]}.{ci}"))
        supplies.append({"name": _s(d), "percent": pct, "color": col})
    life = await _table(s, PRT_LIFECOUNT)
    trays = []
    tname, tdescr, tmax, tlevel, tmedia = [await _table(s, x) for x in
                                           (PRT_INPUT_NAME, PRT_INPUT_DESCR, PRT_INPUT_MAX, PRT_INPUT_LEVEL, PRT_INPUT_MEDIA)]
    for k in tdescr or tname:
        mx, lv = tmax.get(k), tlevel.get(k)
        trays.append({"name": _s(tname.get(k)) or _s(tdescr.get(k)), "media": _s(tmedia.get(k)),
                      "capacity": mx if isinstance(mx, int) and mx > 0 else None,
                      "level": lv if isinstance(lv, int) and lv >= 0 else ("vorhanden" if lv == -3 else None)})
    errs = []
    for v in (await _table(s, HR_PRT_ERR)).values():
        if isinstance(v, bytes):
            bits = int.from_bytes(v[:2].ljust(2, b"\0"), "big")
            errs += [PRINTER_ERRORS[i] for i in range(16) if bits & (0x8000 >> i)]
    alerts = [_s(v) for v in (await _table(s, PRT_ALERT_DESCR)).values() if _s(v)]
    display = [_s(v) for v in (await _table(s, PRT_DISPLAY)).values() if _s(v)]
    serial = None
    try:
        serial = _s((await s.get([PRT_SERIAL])).get(PRT_SERIAL))
    except TimeoutError:
        pass
    model = next((_s(v) for v in (await _table(s, HR_DEV_DESCR)).values() if _s(v)), None)
    return {"supplies": supplies, "page_count": max((v for v in life.values() if isinstance(v, int)), default=None),
            "trays": trays, "errors": sorted(set(errs)), "alerts": alerts[:20], "display": display, "serial": serial,
            "model": model}
