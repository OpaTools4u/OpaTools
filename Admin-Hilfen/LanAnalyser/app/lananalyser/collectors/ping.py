"""Ping-Sweep über das System-ping (kein Admin nötig, auch unter Windows)."""
from __future__ import annotations

import asyncio
import ipaddress

from .local import IS_WINDOWS, run


async def ping(ip: str) -> bool:
    if IS_WINDOWS:
        out = await run(["ping", "-n", "1", "-w", "800", ip], timeout=5)
        # Windows liefert auch bei "Zielhost nicht erreichbar" Exit 0, daher TTL prüfen
        return "TTL=" in out.upper()
    out = await run(["ping", "-c", "1", "-W", "1", ip], timeout=5)
    return "ttl=" in out.lower()


async def sweep(networks: list[str], progress=None, concurrency: int = 64) -> set[str]:
    hosts: list[str] = []
    for n in networks:
        net = ipaddress.ip_network(n, strict=False)
        if net.num_addresses > 4096:
            raise ValueError(f"Netz {n} ist zu groß (max. /20)")
        hosts += [str(h) for h in net.hosts()]
    sem = asyncio.Semaphore(concurrency)
    alive: set[str] = set()
    done = 0

    async def one(ip: str):
        nonlocal done
        async with sem:
            if await ping(ip):
                alive.add(ip)
        done += 1
        if progress and done % 16 == 0:
            progress(done, len(hosts))

    await asyncio.gather(*(one(h) for h in hosts))
    return alive
