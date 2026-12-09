"""Fritzbox per TR-064: eigene Daten, Hostliste (Namen, LAN/WLAN) und Mesh-Topologie (wer hängt an welchem Knoten/Port)."""
from __future__ import annotations

from ..collectors.local import norm_mac


def collect(host: str, user: str | None, password: str | None) -> dict:
    """Synchron, in einem Thread aufrufen. Wirft Exceptions bei Verbindungs-/Anmeldefehlern."""
    from fritzconnection import FritzConnection
    from fritzconnection.lib.fritzhosts import FritzHosts

    fc = FritzConnection(address=host, user=user or None, password=password or None, timeout=10)
    out: dict = {"box": {}, "hosts": [], "mesh": None, "errors": []}

    try:
        di = fc.call_action("DeviceInfo1", "GetInfo")
        out["box"] = {
            "model": di.get("NewModelName"),
            "vendor": di.get("NewManufacturerName"),
            "serial": di.get("NewSerialNumber"),
            "firmware": di.get("NewSoftwareVersion"),
            "hardware": di.get("NewHardwareVersion"),
            "uptime_s": di.get("NewUpTime"),
            "description": di.get("NewDescription"),
        }
    except Exception as e:
        out["box"] = {"model": fc.modelname, "firmware": fc.system_version}
        out["errors"].append(f"DeviceInfo: {e}")

    for svc, action, key in (("LANEthernetInterfaceConfig1", "GetInfo", "NewMACAddress"),):
        try:
            out["box"]["mac"] = norm_mac(fc.call_action(svc, action).get(key))
        except Exception:
            pass

    try:
        wan = fc.call_action("WANIPConnection1", "GetInfo")
        out["box"]["wan_ip"] = wan.get("NewExternalIPAddress")
        out["box"]["wan_status"] = wan.get("NewConnectionStatus")
    except Exception:
        pass

    fh = FritzHosts(fc)
    try:
        for h in fh.get_hosts_info():
            out["hosts"].append({
                "ip": h.get("ip"),
                "name": h.get("name"),
                "mac": norm_mac(h.get("mac")),
                "active": bool(h.get("status")),
                "interface": h.get("interface_type"),
            })
    except Exception as e:
        out["errors"].append(f"Hostliste: {e}")

    try:
        out["mesh"] = fh.get_mesh_topology()
    except Exception as e:
        out["errors"].append(f"Mesh-Topologie: {e}")
    return out


_BANDS = {"2G": "2,4 GHz", "5G": "5 GHz", "6G": "6 GHz"}


def _port_label(name: str, kind: str) -> str:
    """'LAN:1' -> 'LAN 1', 'AP:5G:0' -> 'WLAN 5 GHz'."""
    parts = name.split(":") if name else []
    if parts and parts[0] == "LAN":
        return f"LAN {parts[1]}" if len(parts) > 1 else "LAN"
    if parts and parts[0] in ("AP", "STA"):
        band = _BANDS.get(parts[1], parts[1]) if len(parts) > 1 else ""
        return f"WLAN {band}".strip()
    return name or kind


def mesh_links(mesh: dict | None) -> tuple[list[dict], list[dict]]:
    """Wertet die Mesh-Liste aus.

    Liefert (nodes, links):
      nodes = [{uid, name, macs, model, vendor, firmware, role}]  (macs = alle MACs des Knotens)
      links = [{parent_uid, child_uid, port, kind}] als Baum ab dem Mesh-Master.
    Unverwaltete Switches, die die Fritzbox selbst erkennt, erscheinen als eigene Knoten,
    oft ohne MAC-Adresse.
    """
    if not mesh or "nodes" not in mesh:
        return [], []
    nodes: dict[str, dict] = {}
    iface_name: dict[str, str] = {}
    iface_type: dict[str, str] = {}
    edges: dict[str, list[tuple[str, str]]] = {}
    for n in mesh["nodes"]:
        uid = n.get("uid")
        macs = []
        for m in [n.get("device_mac_address")] + [i.get("mac_address") for i in n.get("node_interfaces", [])]:
            m = norm_mac(m)
            if m and m not in macs:
                macs.append(m)
        nodes[uid] = {
            "uid": uid, "name": n.get("device_name") or "", "macs": macs,
            "model": n.get("device_model"), "vendor": n.get("device_manufacturer"),
            "firmware": n.get("device_firmware_version"), "role": n.get("mesh_role"),
        }
        for itf in n.get("node_interfaces", []):
            iface_name[itf.get("uid")] = itf.get("name") or ""
            iface_type[itf.get("uid")] = itf.get("type") or ""
            for link in itf.get("node_links", []):
                if link.get("state") not in (None, "CONNECTED"):
                    continue
                a, b = link.get("node_1_uid"), link.get("node_2_uid")
                ia, ib = link.get("node_interface_1_uid"), link.get("node_interface_2_uid")
                if not a or not b or a == b:
                    continue
                edges.setdefault(a, []).append((b, ia))
                edges.setdefault(b, []).append((a, ib))

    root = next((u for u, n in nodes.items() if n["role"] == "master"), None)
    if root is None and nodes:
        root = next(iter(nodes))
    links: list[dict] = []
    seen = {root}
    queue = [root]
    while queue:
        cur = queue.pop(0)
        for other, my_if in edges.get(cur, []):
            if other in seen or other not in nodes:
                continue
            seen.add(other)
            queue.append(other)
            kind = iface_type.get(my_if, "")
            links.append({"parent_uid": cur, "child_uid": other,
                          "port": _port_label(iface_name.get(my_if, ""), kind), "kind": kind})
    return list(nodes.values()), links
