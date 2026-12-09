"""Kurzer TCP-Port-Check typischer Dienste, nur zur Erkennung des Gerätetyps (Verbindung auf, sofort wieder zu)."""
from __future__ import annotations

import asyncio

PORTS = {
    21: "FTP", 22: "SSH", 23: "Telnet", 53: "DNS", 80: "HTTP", 102: "S7 (Siemens SPS)",
    135: "MS-RPC", 139: "NetBIOS", 443: "HTTPS", 445: "SMB", 502: "Modbus/TCP", 515: "LPD",
    548: "AFP", 554: "RTSP (Kamera)", 631: "IPP (Drucker)", 1883: "MQTT", 2049: "NFS",
    3389: "RDP", 5000: "Synology DSM / UPnP", 5001: "Synology DSM (HTTPS)", 5353: "mDNS",
    5900: "VNC", 5985: "WinRM", 5986: "WinRM (HTTPS)", 8006: "Proxmox", 8080: "HTTP alt",
    8123: "Home Assistant", 8443: "HTTPS alt", 9100: "Druck (RAW)", 44818: "EtherNet/IP",
    49000: "Fritzbox TR-064", 62078: "Apple iDevice",
}


async def _check(ip: str, port: int, timeout: float) -> bool:
    try:
        _, writer = await asyncio.wait_for(asyncio.open_connection(ip, port), timeout)
    except Exception:
        return False
    writer.close()
    try:
        await writer.wait_closed()
    except Exception:
        pass
    return True


async def scan(ips: list[str], timeout: float = 0.8, concurrency: int = 200, progress=None) -> dict[str, list[int]]:
    sem = asyncio.Semaphore(concurrency)
    result: dict[str, list[int]] = {ip: [] for ip in ips}
    total = len(ips) * len(PORTS)
    done = 0

    async def one(ip, port):
        nonlocal done
        async with sem:
            if await _check(ip, port, timeout):
                result[ip].append(port)
        done += 1
        if progress and done % 100 == 0:
            progress(done, total)

    await asyncio.gather(*(one(ip, p) for ip in ips for p in PORTS))
    for ip in result:
        result[ip].sort()
    return result
