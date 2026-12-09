"""Scan-Ablauf: alle Collector nacheinander, Ergebnisse zusammenführen und in die Datenbank schreiben."""
from __future__ import annotations

import asyncio
import ipaddress
import json
import threading
import traceback

from . import classify, db, events, fritzcaps, secretstore
from .collectors import arp, fritzbox, local, mdns, names, oui, ping, ports, snmp, ssdp, windows

STATE: dict = {"running": False, "phase": None, "progress": None, "log": [], "scan_id": None, "trigger": None, "inventory": True}
_lock = threading.Lock()


def _log(msg: str) -> None:
    STATE["log"].append(f"{db.now()[11:19]}  {msg}")
    STATE["log"] = STATE["log"][-300:]


def _phase(name: str) -> None:
    STATE["phase"] = name
    STATE["progress"] = None
    _log(name)


def start(trigger: str = "manuell", inventory: bool = True) -> bool:
    """Startet einen Scan im Hintergrund-Thread. False, wenn schon einer läuft.
    inventory=False lässt den (langsamen) Windows-Tiefenscan aus, z. B. für kurze Zeitplan-Intervalle."""
    with _lock:
        if STATE["running"]:
            return False
        STATE.update(running=True, phase="Start", progress=None, log=[], trigger=trigger, inventory=inventory)
    t = threading.Thread(target=_thread_main, daemon=True, name="lananalyser-scan")
    t.start()
    return True


def _thread_main() -> None:
    scan_id = db.ex("INSERT INTO scans(started,status,trigger) VALUES(?,?,?)", (db.now(), "läuft", STATE.get("trigger")))
    STATE["scan_id"] = scan_id
    status, summary = "fertig", {}
    try:
        # eigener Event-Loop im Thread: unter Windows ist das der Proactor-Loop, der Subprozesse kann
        summary = asyncio.run(_scan())
    except Exception as e:
        status = "Fehler"
        _log(f"FEHLER: {e}")
        try:
            events.add("scan_error", f"Scan ({STATE.get('trigger')}) abgebrochen: {str(e)[:200]}")
        except Exception:
            pass
        _log(traceback.format_exc(limit=3))
    finally:
        db.ex("UPDATE scans SET finished=?, status=?, summary=?, log=? WHERE id=?",
              (db.now(), status, json.dumps(summary, ensure_ascii=False), "\n".join(STATE["log"]), scan_id))
        STATE.update(running=False, phase=status, progress=None)


async def _scan() -> dict:
    cfg = settings()
    _phase("Lokales Netz ermitteln")
    me = await local.info()
    nets = cfg["networks"] or ([me["network"]] if me["network"] else [])
    if not nets:
        raise RuntimeError("Kein Netz gefunden. Bitte in den Einstellungen ein Netz eintragen.")
    _log(f"Eigener Rechner: {me['hostname']} {me['ip']} – Gateway {me['gateway']} – Netze: {', '.join(nets)}")
    allowed = [ipaddress.ip_network(n, strict=False) for n in nets]

    def in_scope(ip: str | None) -> bool:
        try:
            return bool(ip) and any(ipaddress.ip_address(ip) in n for n in allowed)
        except ValueError:
            return False

    obs: dict[str, dict] = {}

    def o(ip: str) -> dict:
        return obs.setdefault(ip, {"ip": ip, "names": {}})

    # --- Fritzbox
    fb = None
    if cfg["fritz_enabled"]:
        _phase("Fritzbox abfragen (TR-064)")
        try:
            if fritzcaps.simulate() != "off":
                _log(f"TESTMODUS aktiv: {fritzcaps.SIMULATE[fritzcaps.simulate()]['label']}")
            fb = await asyncio.to_thread(fritzcaps.collect, cfg["fritz_host"], cfg["fritz_user"],
                                         secretstore.get_secret("fritz_password"))
            caps = fritzcaps.record_box(fb["box"], True)
            fritzcaps.record_from_collect(fb)
            ver = caps.get("version")
            _log(f"Fritzbox: {fb['box'].get('model')}{' mit FRITZ!OS ' + ver if ver else ''} – {len(fb['hosts'])} bekannte Geräte")
            if caps.get("old"):
                _log(f"Hinweis: FRITZ!OS {ver} ist älter als {fritzcaps.MIN_TEXT}. Was die Box liefert, wird genutzt, "
                     "der Rest kommt aus den eigenen Wegen (Ping/ARP, Namen, mDNS, SSDP, Ports, SNMP).")
            for err in fb["errors"]:
                _log(f"Fritzbox-Hinweis: {err}")
        except Exception as e:
            fritzcaps.record_box(None, False, str(e))
            for k in ("hosts", "wlan", "mesh"):
                fritzcaps.mark(k, False, "Fritzbox nicht erreichbar")
            _log(f"Fritzbox nicht verfügbar ({str(e)[:150]}). Erkennung läuft ohne Fritzbox über die eigenen Wege weiter.")
    else:
        _log("Fritzbox-Abfrage ist aus – Erkennung nur über die eigenen Wege.")

    # --- Ping
    _phase("Ping-Sweep")

    def prog(done, total):
        STATE["progress"] = [done, total]

    alive = await ping.sweep(nets, progress=prog)
    _log(f"{len(alive)} Geräte antworten auf Ping")
    for ip in alive:
        o(ip)["ping"] = True

    # --- ARP
    _phase("ARP-Tabelle lesen")
    for ip, mac in (await arp.table()).items():
        if in_scope(ip):
            o(ip)["mac"] = mac

    # --- Fritzbox-Hostliste einarbeiten (Handys im Standby antworten oft nicht auf Ping)
    fritz_by_mac: dict[str, dict] = {}
    if fb:
        for h in fb["hosts"]:
            if h["mac"]:
                fritz_by_mac[h["mac"]] = h
            if h["active"] and in_scope(h["ip"]):
                e = o(h["ip"])
                e.setdefault("mac", h["mac"])
                if h["name"]:
                    e["names"]["fritzbox"] = h["name"]
                e["fritz"] = h

    # --- eigener Rechner
    if me["ip"] and in_scope(me["ip"]):
        e = o(me["ip"])
        e["mac"] = e.get("mac") or me["mac"]
        e["is_self"] = True
        e["names"]["self"] = me["hostname"]
        e["os"] = me["os"]

    ips = sorted(obs, key=lambda x: ipaddress.ip_address(x))

    # --- Namen
    _phase("Namen auflösen (DNS, NetBIOS)")
    rdns = await asyncio.gather(*(names.reverse_dns(ip) for ip in ips))
    for ip, n in zip(ips, rdns):
        if n:
            obs[ip]["names"]["dns"] = n
    for ip, nb in (await names.netbios(ips)).items():
        if ip in obs:
            obs[ip]["netbios"] = nb
            obs[ip]["names"]["netbios"] = nb["netbios_name"]
            if nb.get("mac") and not obs[ip].get("mac"):
                obs[ip]["mac"] = nb["mac"]

    # --- mDNS
    _phase("mDNS / Bonjour (5 s)")
    try:
        for ip, m in (await asyncio.to_thread(mdns.browse, 5.0)).items():
            if in_scope(ip):
                e = o(ip)
                e["mdns"] = m
                if m.get("instance"):
                    e["names"]["mdns"] = m["instance"]
                elif m.get("hostname"):
                    e["names"]["mdns"] = m["hostname"]
    except Exception as ex:
        _log(f"mDNS fehlgeschlagen: {ex}")

    # --- SSDP
    _phase("SSDP / UPnP (4 s)")
    try:
        for ip, s in (await asyncio.to_thread(ssdp.discover, 4.0)).items():
            if in_scope(ip):
                e = o(ip)
                e["ssdp"] = s
                fn = (s.get("description") or {}).get("friendlyName")
                if fn:
                    e["names"]["upnp"] = fn
    except Exception as ex:
        _log(f"SSDP fehlgeschlagen: {ex}")

    # --- Ports
    if cfg["port_check"]:
        ips = sorted(obs, key=lambda x: ipaddress.ip_address(x))
        _phase(f"Port-Check ({len(ports.PORTS)} Ports je Gerät)")
        for ip, ps in (await ports.scan(ips, progress=prog)).items():
            obs[ip]["ports"] = ps

    # --- SNMP (Switches, Router, Drucker, NAS …)
    if cfg["snmp_enabled"]:
        communities = [c for c in (secretstore.get_secret("snmp_communities") or "public").split("\n") if c.strip()]
        ips = sorted(obs, key=lambda x: ipaddress.ip_address(x))
        _phase(f"SNMP abfragen ({len(communities)} Community)")
        sem = asyncio.Semaphore(40)

        async def probe(ip):
            async with sem:
                return ip, await snmp.probe(ip, communities)

        found = [(ip, r) for ip, r in await asyncio.gather(*(probe(ip) for ip in ips)) if r]
        _log(f"SNMP antwortet bei {len(found)} Geräten: " + ", ".join(f"{ip} ({r[1].get('name') or '?'})" for ip, r in found))
        sem2 = asyncio.Semaphore(4)

        async def deep(ip, comm, system):
            async with sem2:
                try:
                    obs[ip]["snmp"] = await snmp.collect(ip, comm, system)
                except Exception as ex:
                    _log(f"SNMP-Abfrage {ip} unvollständig: {ex}")
                    obs[ip]["snmp"] = {"system": system}

        await asyncio.gather(*(deep(ip, c, sysinfo) for ip, (c, sysinfo) in found))
        for ip, _ in found:
            sn = obs[ip]["snmp"]
            if sn.get("system", {}).get("name"):
                obs[ip]["names"]["snmp"] = sn["system"]["name"]
            if sn.get("fdb"):
                _log(f"  {ip}: {len(sn.get('interfaces', []))} Ports, {len(sn['fdb'])} MAC-Einträge, "
                     f"{len(sn.get('lldp', []))} LLDP-Nachbarn, {len(sn.get('vlans', []))} VLANs")
            if sn.get("printer"):
                _log(f"  {ip}: Drucker, {len(sn['printer']['supplies'])} Verbrauchsmaterialien, "
                     f"Seitenzähler {sn['printer'].get('page_count')}")

    # --- Hersteller
    _phase("Hersteller zuordnen")
    await asyncio.to_thread(oui.ensure_list, _log)
    for e in obs.values():
        e["vendor"] = oui.vendor(e.get("mac"))

    _phase("Ergebnisse speichern")
    summary = _store(obs, me, fb)

    events.check_offline()

    # --- Windows-Tiefenscan
    if cfg["windows_enabled"] and not STATE.get("inventory", True):
        _log("Windows-Inventar: bei diesem Zeitplan ausgelassen")
    elif cfg["windows_enabled"]:
        targets = windows_targets(obs)
        if targets:
            _phase(f"Windows-Inventar ({len(targets)} Rechner)")
            for i, (aid, ip, mode) in enumerate(targets):
                STATE["progress"] = [i, len(targets)]
                name = (db.q1("SELECT COALESCE(custom_name,name) n FROM assets WHERE id=?", (aid,)) or {}).get("n") or ip
                try:
                    await asyncio.to_thread(inventory_windows, aid, ip, mode)
                    _log(f"  {name}: Inventar gelesen ({'lokal' if mode == 'local' else 'WinRM'})")
                except Exception as ex:
                    _log(f"  {name}: Windows-Inventar fehlgeschlagen: {str(ex)[:200]}")
        else:
            _log("Windows-Inventar: keine erreichbaren Rechner (WinRM-Zugang in den Einstellungen hinterlegen)")
    _log(f"Fertig: {summary['seen']} Geräte gesehen, davon {summary['new']} neu.")
    return summary


# ------------------------------------------------------------------ Windows-Inventar
INV_STATE: dict[int, dict] = {}


def windows_targets(obs: dict[str, dict] | None = None) -> list[tuple[int, str, str]]:
    """(asset_id, ip, 'local'|'remote') für den eigenen Rechner (falls Windows) und Rechner mit offenem WinRM-Port."""
    out = []
    has_creds = bool(db.get_setting("windows_user", "")) and secretstore.has_secret("windows_password")
    for a in db.q("SELECT a.id, a.is_self, i.ip FROM assets a JOIN interfaces i ON i.asset_id=a.id WHERE a.online=1"):
        if a["is_self"] and local.IS_WINDOWS:
            out.append((a["id"], a["ip"], "local"))
            continue
        ports_ = (obs or {}).get(a["ip"], {}).get("ports")
        if ports_ is None:
            snap = db.q1("SELECT data FROM snapshots WHERE asset_id=? AND collector='discovery' ORDER BY id DESC LIMIT 1", (a["id"],))
            ports_ = json.loads(snap["data"]).get("ports", []) if snap else []
        if has_creds and 5985 in (ports_ or []):
            out.append((a["id"], a["ip"], "remote"))
    seen, res = set(), []
    for t in out:
        if t[0] not in seen:
            seen.add(t[0])
            res.append(t)
    return res


def inventory_windows(aid: int, ip: str, mode: str) -> dict:
    missing = bool(db.get_setting("windows_missing_updates", False))
    INV_STATE[aid] = {"running": True, "error": None, "started": db.now()}
    try:
        if mode == "local":
            inv = windows.run_local(missing_updates=missing)
        else:
            inv = windows.run_remote(ip, db.get_setting("windows_user", ""), secretstore.get_secret("windows_password") or "",
                                     missing_updates=missing)
        _store_windows(aid, inv, mode)
        INV_STATE[aid] = {"running": False, "error": None, "finished": db.now()}
        return inv
    except Exception as e:
        INV_STATE[aid] = {"running": False, "error": str(e)[:500], "finished": db.now()}
        raise


def _store_windows(aid: int, inv: dict, mode: str) -> None:
    ts = db.now()
    # BitLocker-Wiederherstellungsschlüssel nur verschlüsselt ablegen, nie im Klartext in der Datenbank
    keys = {}
    for vol in inv.get("bitlocker") or []:
        for k in vol.get("recovery_keys") or []:
            if k.get("key"):
                keys.setdefault(vol.get("drive") or "?", []).append({"id": k.get("id"), "key": k["key"]})
                k["key"] = None
                k["stored"] = True
    if keys:
        secretstore.set_secret(f"bitlocker:{aid}", json.dumps(keys))
    # Änderungen an der Software gegenüber dem letzten Inventar
    prev = db.q1("SELECT data FROM snapshots WHERE asset_id=? AND collector='windows' ORDER BY id DESC LIMIT 1", (aid,))
    if prev and inv.get("software") is not None:
        old = {s["name"]: s.get("version") for s in json.loads(prev["data"]).get("software") or []}
        new = {s["name"]: s.get("version") for s in inv.get("software") or []}
        inv["changes"] = {
            "since": json.loads(prev["data"]).get("collected_at"),
            "added": sorted(n for n in new if n not in old),
            "removed": sorted(n for n in old if n not in new),
            "updated": sorted(f"{n}: {old[n]} → {new[n]}" for n in new if n in old and old[n] != new[n]),
        }
    inv["mode"] = mode
    try:
        events.windows_inventory(aid, json.loads(prev["data"]) if prev else None, inv)
    except Exception as e:
        _log(f"Meldungen aus Windows-Inventar: {e}")
    db.ex("INSERT INTO snapshots(asset_id,collector,ts,data) VALUES(?,?,?,?)",
          (aid, "windows", ts, json.dumps(inv, ensure_ascii=False, default=str)))
    db.ex("DELETE FROM snapshots WHERE asset_id=? AND collector='windows' AND id NOT IN"
          " (SELECT id FROM snapshots WHERE asset_id=? AND collector='windows' ORDER BY id DESC LIMIT 10)", (aid, aid))
    _conn_from_nics(aid, inv)
    s = windows.summary(inv)
    db.ex("UPDATE assets SET vendor=COALESCE(?,vendor), model=COALESCE(?,model), serial=COALESCE(?,serial),"
          " os=COALESCE(?,os), workgroup=COALESCE(?,workgroup), firmware=COALESCE(?,firmware),"
          " name=COALESCE(name,?), type=CASE WHEN type_manual=1 OR type IN ('server','hypervisor') THEN type ELSE 'pc' END WHERE id=?",
          (s["vendor"], s["model"], s["serial"], s["os"], s["workgroup"], s["firmware"], s["name"], aid))


_WIFI = ("wi-fi", "wifi", "wireless", "wlan", "802.11")


def _conn_from_nics(aid: int, inv: dict) -> None:
    """LAN/WLAN ohne Fritzbox: Windows kennt die Art seiner Netzwerkkarten. Nur setzen, wo noch nichts steht."""
    from .collectors.local import norm_mac
    for nic in inv.get("nics") or []:
        mac = norm_mac(nic.get("mac"))
        if not mac:
            continue
        text = f"{nic.get('name') or ''} {nic.get('description') or ''}".lower()
        kind = "WLAN" if any(w in text for w in _WIFI) else "LAN"
        db.ex("UPDATE interfaces SET conn_type=? WHERE asset_id=? AND mac=? AND conn_type IS NULL", (kind, aid, mac))


def start_inventory(aid: int) -> bool:
    """Inventar eines einzelnen Geräts im Hintergrund abrufen (Knopf in der Detailansicht)."""
    if INV_STATE.get(aid, {}).get("running"):
        return False
    a = db.q1("SELECT a.id, a.is_self, i.ip FROM assets a JOIN interfaces i ON i.asset_id=a.id WHERE a.id=?", (aid,))
    if not a:
        raise ValueError("Gerät nicht gefunden")
    mode = "local" if a["is_self"] and local.IS_WINDOWS else "remote"
    if mode == "remote" and not (db.get_setting("windows_user", "") and secretstore.has_secret("windows_password")):
        raise ValueError("Für andere Rechner bitte zuerst unter Einstellungen → Windows einen Zugang hinterlegen")
    INV_STATE[aid] = {"running": True, "error": None, "started": db.now()}

    def run():
        try:
            inventory_windows(aid, a["ip"], mode)
        except Exception:
            pass

    threading.Thread(target=run, daemon=True).start()
    return True


# ------------------------------------------------------------------ Speichern
NAME_ORDER = ("fritzbox", "self", "snmp", "netbios", "mdns", "upnp", "dns")


def _best_name(e: dict) -> str | None:
    for k in NAME_ORDER:
        if e["names"].get(k):
            return e["names"][k]
    return None


def _find_asset(mac: str | None, ip: str) -> int | None:
    if mac:
        row = db.q1("SELECT asset_id FROM interfaces WHERE mac=?", (mac,))
        if row:
            return row["asset_id"]
        return None
    row = db.q1("SELECT asset_id FROM interfaces WHERE mac IS NULL AND ip=?", (ip,))
    return row["asset_id"] if row else None


def _dedupe(obs: dict[str, dict], gateway: str | None) -> dict[str, dict]:
    """Mehrere IPs mit derselben MAC: meist Proxy-ARP von Repeatern/Fritzbox für fremde Geräte.
    Behalten wird die IP mit echten Hinweisen (Gateway, Fritzbox-Eintrag, Name), die übrigen fallen weg."""
    groups: dict[str, list[str]] = {}
    for ip, e in obs.items():
        if e.get("mac"):
            groups.setdefault(e["mac"], []).append(ip)
    drop: set[str] = set()
    for mac, ips in groups.items():
        if len(ips) < 2:
            continue
        def score(ip):
            e = obs[ip]
            return (ip == gateway, bool(e.get("is_self")), bool(e.get("fritz")), len(e["names"]), bool(e.get("ping")))
        best = max(ips, key=score)
        for ip in ips:
            if ip != best and not obs[ip].get("fritz") and not obs[ip]["names"]:
                drop.add(ip)
            elif ip != best:
                obs[ip]["mac"] = None  # eigene IP behalten, aber nicht mit dem anderen Gerät verschmelzen
    return {ip: e for ip, e in obs.items() if ip not in drop}


def _store(obs: dict[str, dict], me: dict, fb: dict | None) -> dict:
    obs = _dedupe(obs, me.get("gateway"))
    if fb and fb.get("mesh"):
        try:
            (db.DATA_DIR / "fritz_mesh.json").write_text(json.dumps(fb["mesh"], indent=1, ensure_ascii=False), encoding="utf-8")
        except OSError:
            pass
    ts = db.now()
    seen_ids: set[int] = set()
    new = 0
    by_mac: dict[str, int] = {}
    gateway_id = None
    snmp_by_aid: dict[int, dict] = {}
    # beim allerersten Scan ist jedes Gerät „neu“; das wäre keine sinnvolle Meldung
    first_scan = not db.q1("SELECT id FROM assets LIMIT 1")

    for ip, e in obs.items():
        mac = e.get("mac")
        e["name"] = _best_name(e)
        e["is_gateway"] = ip == me.get("gateway")
        if e["is_gateway"] and fb:
            e["vendor"] = e.get("vendor") or fb["box"].get("vendor")
        aid = _find_asset(mac, ip)
        guessed = classify.guess(e)
        desc = (e.get("ssdp") or {}).get("description") or {}
        txt = (e.get("mdns") or {}).get("txt") or {}
        model = desc.get("modelName") or txt.get("md") or txt.get("ty") or txt.get("model")
        vendor = desc.get("manufacturer") or e.get("vendor")
        serial = desc.get("serialNumber")
        firmware = None
        sn = e.get("snmp") or {}
        if sn:
            ent, prt = sn.get("entity") or {}, sn.get("printer") or {}
            model = ent.get("model") or prt.get("model") or model
            serial = ent.get("serial") or prt.get("serial") or serial
            firmware = ent.get("firmware") or ent.get("software")
            vendor = vendor or sn.get("system", {}).get("vendor")
        if e["is_gateway"] and fb:
            b = fb["box"]
            model, vendor, serial = b.get("model") or model, b.get("vendor") or vendor, b.get("serial") or serial
        if aid is None:
            aid = db.ex(
                "INSERT INTO assets(name,type,vendor,model,serial,os,workgroup,is_self,online,first_seen,last_seen)"
                " VALUES(?,?,?,?,?,?,?,?,1,?,?)",
                (e["name"], guessed, vendor, model, serial, e.get("os"),
                 (e.get("netbios") or {}).get("workgroup"), 1 if e.get("is_self") else 0, ts, ts))
            db.ex("INSERT INTO interfaces(asset_id,mac,ip,vendor,conn_type,last_seen) VALUES(?,?,?,?,?,?)",
                  (aid, mac, ip, e.get("vendor"), _conn_type(e), ts))
            new += 1
            if first_scan is False:
                events.add("new", f"Neues Gerät: {e['name'] or ip} ({ip}{', ' + vendor if vendor else ''})", aid,
                           {"ip": ip, "mac": mac, "vendor": vendor})
        else:
            cur = db.q1("SELECT * FROM assets WHERE id=?", (aid,))
            old_ip = (db.q1("SELECT ip FROM interfaces WHERE asset_id=? AND (mac IS ? OR (mac IS NULL AND ip=?))", (aid, mac, ip)) or {}).get("ip")
            if cur.get("offline_notified"):
                events.add("online", f"{events.name(aid)} ist wieder im Netz ({ip}).", aid)
                db.ex("UPDATE assets SET offline_notified=0 WHERE id=?", (aid,))
            if old_ip and old_ip != ip:
                events.add("ip", f"{events.name(aid)}: IP-Adresse {old_ip} → {ip}", aid, {"old": old_ip, "new": ip})
            db.ex("UPDATE assets SET name=COALESCE(?,name), type=CASE WHEN type_manual=1 THEN type ELSE ? END,"
                  " vendor=COALESCE(?,vendor), model=COALESCE(?,model), serial=COALESCE(?,serial),"
                  " os=COALESCE(?,os), workgroup=COALESCE(?,workgroup), is_self=?, online=1, last_seen=? WHERE id=?",
                  (e["name"], guessed if guessed != "unknown" or cur["type"] == "unknown" else cur["type"],
                   vendor, model, serial, e.get("os"), (e.get("netbios") or {}).get("workgroup"),
                   1 if e.get("is_self") else 0, ts, aid))
            db.ex("UPDATE interfaces SET ip=?, vendor=COALESCE(?,vendor), conn_type=COALESCE(?,conn_type), last_seen=?"
                  " WHERE asset_id=? AND (mac IS ? OR (mac IS NULL AND ip=?))",
                  (ip, e.get("vendor"), _conn_type(e), ts, aid, mac, ip))
        seen_ids.add(aid)
        if firmware:
            db.ex("UPDATE assets SET firmware=? WHERE id=?", (firmware, aid))
        if sn:
            snmp_by_aid[aid] = sn
            db.ex("INSERT INTO snapshots(asset_id,collector,ts,data) VALUES(?,?,?,?)",
                  (aid, "snmp", ts, json.dumps(sn, ensure_ascii=False, default=str)))
            db.ex("DELETE FROM snapshots WHERE asset_id=? AND collector='snmp' AND id NOT IN"
                  " (SELECT id FROM snapshots WHERE asset_id=? AND collector='snmp' ORDER BY id DESC LIMIT 10)",
                  (aid, aid))
        if mac:
            by_mac[mac] = aid
        if e["is_gateway"]:
            gateway_id = aid
            if fb:
                db.ex("UPDATE assets SET firmware=? WHERE id=?", (fb["box"].get("firmware"), aid))
        snap = {k: v for k, v in e.items() if k not in ("names", "snmp")}
        snap["names"] = e["names"]
        db.ex("INSERT INTO snapshots(asset_id,collector,ts,data) VALUES(?,?,?,?)",
              (aid, "discovery", ts, json.dumps(snap, ensure_ascii=False, default=str)))
        db.ex("DELETE FROM snapshots WHERE asset_id=? AND collector='discovery' AND id NOT IN"
              " (SELECT id FROM snapshots WHERE asset_id=? AND collector='discovery' ORDER BY id DESC LIMIT 20)",
              (aid, aid))

    if gateway_id and fb:
        db.ex("INSERT INTO snapshots(asset_id,collector,ts,data) VALUES(?,?,?,?)",
              (gateway_id, "fritzbox", ts, json.dumps(fb["box"], ensure_ascii=False, default=str)))

    # Eigene Online-Historie: je Scan festhalten, wer da war (funktioniert ohne Fritzbox)
    scan_id = STATE.get("scan_id")
    for aid in seen_ids:
        db.ex("INSERT OR IGNORE INTO presence(asset_id, scan_id, ts) VALUES(?,?,?)", (aid, scan_id, ts))
    db.prune_presence()

    # Offline markieren
    if seen_ids:
        db.ex(f"UPDATE assets SET online=0 WHERE id NOT IN ({','.join('?' * len(seen_ids))})", list(seen_ids))

    _update_links(by_mac, gateway_id, fb, snmp_by_aid)
    if gateway_id:
        db.set_setting("gateway_asset_id", gateway_id)
    return {"seen": len(seen_ids), "new": new}


def _conn_type(e: dict) -> str | None:
    itf = ((e.get("fritz") or {}).get("interface") or "").lower()
    if "802.11" in itf or "wlan" in itf:
        return "WLAN"
    if "ethernet" in itf:
        return "LAN"
    return None


def _snmp_links(by_mac: dict[str, int], gateway_id: int | None, snmp_by_aid: dict[int, dict], fb: dict | None) -> dict[int, tuple[int, str]]:
    """Switch-Port-Zuordnung aus den MAC-Tabellen der Switches.

    Für jedes Gerät wird unter allen Switches, die seine MAC kennen, der Port mit den wenigsten
    gelernten MACs gewählt (= direkt angeschlossen). Uplinks Richtung Fritzbox (dort ist die
    MAC des Routers gelernt) zählen nicht. Liefert {kind_asset: (switch_asset, port)}.
    """
    gw_macs = {r["mac"] for r in db.q("SELECT mac FROM interfaces WHERE asset_id=? AND mac IS NOT NULL", (gateway_id,))} if gateway_id else set()
    if fb and fb.get("box", {}).get("mac"):
        gw_macs.add(fb["box"]["mac"])
    switches = {aid: sn for aid, sn in snmp_by_aid.items() if sn.get("fdb")}
    best: dict[int, tuple[int, int, str]] = {}   # kind -> (anzahl, switch, port)
    for sw, sn in switches.items():
        fdb = sn["fdb"]
        per_port: dict[str, int] = {}
        uplinks = set()
        for mac, e in fdb.items():
            per_port[e["port"]] = per_port.get(e["port"], 0) + 1
            if mac in gw_macs:
                uplinks.add(e["port"])
        own = set(sn.get("own_macs") or [])
        for mac, e in fdb.items():
            child = by_mac.get(mac)
            if not child or child == sw or mac in own or e["port"] in uplinks:
                continue
            cand = (per_port[e["port"]], sw, e["port"])
            if child not in best or cand[0] < best[child][0]:
                best[child] = cand
    return {child: (sw, port) for child, (_, sw, port) in best.items()}


def _update_links(by_mac: dict[str, int], gateway_id: int | None, fb: dict | None,
                  snmp_by_aid: dict[int, dict] | None = None) -> None:
    """Baut den logischen Baum neu auf. Reihenfolge: manuell > Switch-MAC-Tabelle (SNMP) > Fritzbox-Mesh > Router."""
    manual = {r["child_id"] for r in db.q("SELECT child_id FROM links WHERE source='manual'")}
    db.ex("DELETE FROM links WHERE source != 'manual'")
    linked: set[int] = set(manual)
    snmp_parent = _snmp_links(by_mac, gateway_id, snmp_by_aid or {}, fb)
    for child, (sw, port) in snmp_parent.items():
        if child not in linked:
            db.ex("INSERT INTO links(child_id,parent_id,port,source) VALUES(?,?,?,?)", (child, sw, port, "snmp"))
            linked.add(child)
    snmp_switches = {aid for aid, sn in (snmp_by_aid or {}).items() if sn.get("fdb")}
    if fb and fb.get("mesh"):
        nodes, links = fritzbox.mesh_links(fb["mesh"])
        parents = {lk["parent_uid"] for lk in links}
        # Namen -> Asset (nur eindeutige Namen), für Knoten mit abweichender MAC (z. B. Repeater mit Zufalls-MAC)
        by_name: dict[str, list[int]] = {}
        for a in db.q("SELECT id, name, custom_name FROM assets"):
            for nm in {a["name"], a["custom_name"]}:
                if nm:
                    by_name.setdefault(nm.strip().lower(), []).append(a["id"])
        uid_to_asset: dict[str, int] = {}
        gw_uid = next((n["uid"] for n in nodes if n.get("role") == "master"), None)
        for n in nodes:
            aid = next((by_mac[m] for m in n["macs"] if m in by_mac), None)
            if aid is None and n["uid"] == gw_uid:
                aid = gateway_id
            if aid is None and n["name"]:
                cand = by_name.get(n["name"].strip().lower(), [])
                if len(cand) == 1:
                    aid = cand[0]
            if aid is None and n["uid"] in parents:
                aid = _pseudo_node(n)
            if aid is None:
                continue
            uid_to_asset[n["uid"]] = aid
            if n.get("role") in ("master", "slave") and n.get("vendor"):
                db.ex("UPDATE assets SET model=COALESCE(?,model), firmware=COALESCE(?,firmware), vendor=COALESCE(vendor,?),"
                      " type=CASE WHEN type_manual=1 THEN type WHEN ?='slave' THEN 'repeater' ELSE type END WHERE id=?",
                      (n.get("model"), n.get("firmware"), n.get("vendor"), n.get("role"), aid))
        # Die Fritzbox zeichnet einen "Switch", wenn hinter einem LAN-Port mehrere Geräte hängen. Ist das in
        # Wahrheit ein per SNMP bekannter Switch (der oberste, ohne SNMP-Elternteil), tritt er an dessen Stelle.
        pseudo_ids = {aid for uid, aid in uid_to_asset.items() if db.get_setting(f"mesh_node:{uid}") == aid}
        for lk in links:
            p_aid = uid_to_asset.get(lk["parent_uid"])
            if p_aid not in pseudo_ids:
                continue
            tops = [uid_to_asset.get(l2["child_uid"]) for l2 in links if l2["parent_uid"] == lk["parent_uid"]]
            tops = [t for t in tops if t in snmp_switches and t not in snmp_parent]
            if len(tops) == 1:
                up = next((l2 for l2 in links if l2["child_uid"] == lk["parent_uid"]), None)
                if up and uid_to_asset.get(up["parent_uid"]):
                    uid_to_asset[lk["parent_uid"]] = tops[0]
                    if tops[0] not in linked:
                        db.ex("INSERT INTO links(child_id,parent_id,port,source) VALUES(?,?,?,?)",
                              (tops[0], uid_to_asset[up["parent_uid"]], up["port"], "fritzbox-mesh"))
                        linked.add(tops[0])
                    db.ex("DELETE FROM assets WHERE id=?", (p_aid,))
                    pseudo_ids.discard(p_aid)
        for lk in links:
            child, parent = uid_to_asset.get(lk["child_uid"]), uid_to_asset.get(lk["parent_uid"])
            if child and parent and child not in linked and child != parent:
                db.ex("INSERT INTO links(child_id,parent_id,port,source) VALUES(?,?,?,?)",
                      (child, parent, lk["port"], "fritzbox-mesh"))
                linked.add(child)
    if gateway_id:
        for a in db.q("SELECT a.id, i.conn_type FROM assets a LEFT JOIN interfaces i ON i.asset_id=a.id"):
            if a["id"] in linked or a["id"] == gateway_id:
                continue
            db.ex("INSERT OR IGNORE INTO links(child_id,parent_id,port,source) VALUES(?,?,?,?)",
                  (a["id"], gateway_id, a["conn_type"] or "unbekannt", "gateway"))
            linked.add(a["id"])


def _pseudo_node(n: dict) -> int:
    """Knoten aus der Mesh-Liste ohne eigene IP (meist ein unverwalteter Switch) als Gerät anlegen."""
    key = f"mesh_node:{n['uid']}"
    aid = db.get_setting(key)
    if aid and not db.q1("SELECT id FROM assets WHERE id=?", (aid,)):
        aid = None
    ts = db.now()
    name = n["name"] or "Switch"
    if aid is None:
        aid = db.ex("INSERT INTO assets(name,type,vendor,model,notes,online,first_seen,last_seen) VALUES(?,?,?,?,?,1,?,?)",
                    (name, "switch", n.get("vendor"), n.get("model"),
                     "Von der Fritzbox erkannt (Switch ohne eigene IP-Adresse).", ts, ts))
        db.set_setting(key, aid)
    else:
        db.ex("UPDATE assets SET name=?, online=1, last_seen=? WHERE id=?", (name, ts, aid))
    return aid


# ------------------------------------------------------------------ Einstellungen
DEFAULTS = {
    "networks": [],              # leer = automatisch das Netz des eigenen Rechners
    "fritz_enabled": True,
    "fritz_host": "fritz.box",
    "fritz_user": "",
    "port_check": True,
    "snmp_enabled": True,
    "windows_enabled": True,
    "windows_user": "",          # Konto für WinRM, z. B. ".\\Administrator" oder "PC-NAME\\robert"
    "windows_missing_updates": False,
    "internet_enabled": False,     # Fritzbox regelmäßig nach Internet-Auslastung fragen
    "internet_interval": 3,        # Sekunden zwischen den Abtastungen
    "internet_perdevice": True,
    "fritz_simulate": "off",       # Testmodus: "old" = FRITZ!OS 7.29 vortäuschen, "none" = keine Fritzbox    # auch pro Gerät (interne Fritzbox-Oberfläche, kann je nach FRITZ!OS fehlen)
    "floors": [{"id": 0, "name": "Erdgeschoss"}, {"id": 1, "name": "1. Obergeschoss"}, {"id": 2, "name": "2. Obergeschoss"}],
    "floorplan": [[40, 40], [960, 40], [960, 360], [440, 360], [440, 660], [40, 660]],
    "walls": {},                 # {"0": [{"points": [[x,y],…], "kind": "wall"|"line"}], …} je Etage, nur optisch
}


def settings() -> dict:
    s = {k: db.get_setting(k, v) for k, v in DEFAULTS.items()}
    # ältere Versionen speicherten die Etagen als reine Namensliste; die Position war die ID
    s["floors"] = [f if isinstance(f, dict) else {"id": i, "name": str(f)} for i, f in enumerate(s["floors"])]
    return s
