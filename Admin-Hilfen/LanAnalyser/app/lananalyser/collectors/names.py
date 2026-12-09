"""Namensauflösung: Reverse-DNS (die Fritzbox kennt die Gerätenamen) und NetBIOS (Windows-Name + Arbeitsgruppe)."""
from __future__ import annotations

import asyncio
import random
import socket
import struct


async def reverse_dns(ip: str) -> str | None:
    loop = asyncio.get_running_loop()
    try:
        name, _, _ = await asyncio.wait_for(loop.run_in_executor(None, socket.gethostbyaddr, ip), 2)
    except Exception:
        return None
    if name == ip:
        return None
    for suffix in (".fritz.box", ".local", ".lan", ".home", ".localdomain"):
        if name.lower().endswith(suffix):
            name = name[: -len(suffix)]
    return name


def _nbstat_packet() -> bytes:
    tid = random.randint(0, 0xFFFF)
    header = struct.pack(">HHHHHH", tid, 0x0000, 1, 0, 0, 0)
    # Name "*" (Wildcard) in NetBIOS-Kodierung, auf 16 Bytes mit 0x00 aufgefüllt
    raw = b"*" + b"\x00" * 15
    enc = bytes(b for c in raw for b in (0x41 + (c >> 4), 0x41 + (c & 0x0F)))
    question = bytes([32]) + enc + b"\x00" + struct.pack(">HH", 0x0021, 0x0001)
    return header + question


def _parse_nbstat(data: bytes) -> dict | None:
    try:
        # Header 12 + Name (34) + Type/Class 4 + TTL 4 + RDLENGTH 2 = 56
        off = 12
        off += 1 + data[12] + 1  # Namenslabel + Nullbyte
        off += 2 + 2 + 4 + 2
        count = data[off]
        off += 1
        names = []
        for _ in range(count):
            nm = data[off:off + 15].decode("ascii", errors="replace").strip()
            suffix = data[off + 15]
            flags = struct.unpack(">H", data[off + 16:off + 18])[0]
            names.append((nm, suffix, bool(flags & 0x8000)))
            off += 18
        mac_bytes = data[off:off + 6]
        host = next((n for n, s, g in names if s == 0x00 and not g), None)
        group = next((n for n, s, g in names if s == 0x00 and g), None)
        mac = ":".join(f"{b:02X}" for b in mac_bytes) if len(mac_bytes) == 6 and any(mac_bytes) else None
        return {"netbios_name": host, "workgroup": group, "mac": mac}
    except Exception:
        return None


async def netbios(ips: list[str], timeout: float = 2.0) -> dict[str, dict]:
    """Schickt eine NBSTAT-Anfrage an UDP 137 jeder IP und sammelt die Antworten."""
    results: dict[str, dict] = {}
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setblocking(False)
    try:
        sock.bind(("", 0))
        pkt = _nbstat_packet()
        for ip in ips:
            try:
                sock.sendto(pkt, (ip, 137))
            except OSError:
                pass
        loop = asyncio.get_running_loop()
        end = loop.time() + timeout
        while loop.time() < end:
            try:
                data, (ip, _) = sock.recvfrom(2048)
            except (BlockingIOError, InterruptedError):
                await asyncio.sleep(0.05)
                continue
            except OSError:  # Windows meldet ICMP-Unreachable als ConnectionResetError
                await asyncio.sleep(0.01)
                continue
            parsed = _parse_nbstat(data)
            if parsed and parsed.get("netbios_name"):
                results[ip] = parsed
    finally:
        sock.close()
    return results
