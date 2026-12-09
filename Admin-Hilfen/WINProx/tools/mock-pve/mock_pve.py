#!/usr/bin/env python3
"""Minimaler Proxmox-VE-API-Simulator für Tests der WinProx-GUI (kein echter Server!).

Startet HTTPS auf Port 8006 mit selbstsigniertem Zertifikat und beantwortet die
wichtigsten /api2/json-Endpunkte mit Beispieldaten. Schreibende Aufrufe werden
protokolliert (mock_requests.log) und mit einer UPID beantwortet.
"""
import json, ssl, sys, time, re, os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

NOW = int(time.time())
LOG = os.path.join(os.path.dirname(os.path.abspath(__file__)), "mock_requests.log")

def upid(node, typ, id_):
    return f"UPID:{node}:0000ABCD:00001234:{NOW:08X}:{typ}:{id_}:root@pam:"

TASKS = [
    {"upid": upid("pve1", "vzdump", "100"), "node": "pve1", "type": "vzdump", "id": "100", "user": "root@pam", "status": "OK", "starttime": NOW - 3600, "endtime": NOW - 3500},
    {"upid": upid("pve1", "qmstart", "101"), "node": "pve1", "type": "qmstart", "id": "101", "user": "root@pam", "status": "OK", "starttime": NOW - 600, "endtime": NOW - 595},
]

RES = [
    {"id": "node/pve1", "type": "node", "node": "pve1", "status": "online", "cpu": 0.12, "maxcpu": 16, "mem": 24e9, "maxmem": 64e9, "disk": 20e9, "maxdisk": 100e9, "uptime": 864000},
    {"id": "qemu/100", "type": "qemu", "node": "pve1", "vmid": 100, "name": "win11-desktop", "status": "running", "cpu": 0.07, "maxcpu": 4, "mem": 6e9, "maxmem": 8e9, "disk": 0, "maxdisk": 128e9, "uptime": 7200, "template": 0, "tags": "windows"},
    {"id": "qemu/101", "type": "qemu", "node": "pve1", "vmid": 101, "name": "debian-test", "status": "stopped", "cpu": 0, "maxcpu": 2, "mem": 0, "maxmem": 2e9, "disk": 0, "maxdisk": 32e9, "uptime": 0, "template": 0},
    {"id": "lxc/200", "type": "lxc", "node": "pve1", "vmid": 200, "name": "debian-ct", "status": "running", "cpu": 0.01, "maxcpu": 1, "mem": 1.5e8, "maxmem": 5.12e8, "disk": 1.2e9, "maxdisk": 8e9, "uptime": 86400, "template": 0},
    {"id": "storage/pve1/local", "type": "storage", "node": "pve1", "storage": "local", "status": "available", "content": "iso,vztmpl,backup", "plugintype": "dir", "disk": 20e9, "maxdisk": 100e9, "shared": 0},
    {"id": "storage/pve1/local-lvm", "type": "storage", "node": "pve1", "storage": "local-lvm", "status": "available", "content": "images,rootdir", "plugintype": "lvmthin", "disk": 150e9, "maxdisk": 800e9, "shared": 0},
]

STORAGES = [
    {"storage": "local", "type": "dir", "content": "iso,vztmpl,backup", "total": 100e9, "used": 20e9, "avail": 80e9, "active": 1, "enabled": 1, "shared": 0},
    {"storage": "local-lvm", "type": "lvmthin", "content": "images,rootdir", "total": 800e9, "used": 150e9, "avail": 650e9, "active": 1, "enabled": 1, "shared": 0},
]

CONTENT = {
    "local": [
        {"volid": "local:iso/debian-13.2.0-amd64-netinst.iso", "content": "iso", "format": "iso", "size": 784334848, "ctime": NOW - 600},
        {"volid": "local:iso/debian-12.7.0-amd64-netinst.iso", "content": "iso", "format": "iso", "size": 661651456, "ctime": NOW - 86400 * 30},
        {"volid": "local:iso/Win11_24H2_German_x64.iso", "content": "iso", "format": "iso", "size": 5819484160, "ctime": NOW - 86400 * 10},
        {"volid": "local:vztmpl/debian-13-standard_13.1-2_amd64.tar.zst", "content": "vztmpl", "format": "tzst", "size": 131072000, "ctime": NOW - 300},
        {"volid": "local:vztmpl/debian-12-standard_12.7-1_amd64.tar.zst", "content": "vztmpl", "format": "tzst", "size": 126538397, "ctime": NOW - 86400 * 40},
        {"volid": "local:backup/vzdump-qemu-100-2026_11_09-01_00_02.vma.zst", "content": "backup", "format": "vma.zst", "size": 18e9, "vmid": 100, "ctime": NOW - 3600, "notes": "win11-desktop"},
        {"volid": "local:backup/vzdump-lxc-200-2026_11_08-01_00_02.tar.zst", "content": "backup", "format": "tar.zst", "size": 4.5e8, "vmid": 200, "ctime": NOW - 90000, "notes": "pihole"},
    ],
    "local-lvm": [
        {"volid": "local-lvm:vm-100-disk-0", "content": "images", "format": "raw", "size": 128e9, "vmid": 100},
        {"volid": "local-lvm:vm-101-disk-0", "content": "images", "format": "raw", "size": 32e9, "vmid": 101},
        {"volid": "local-lvm:vm-200-disk-0", "content": "rootdir", "format": "raw", "size": 8e9, "vmid": 200},
    ],
}

def rrd(n=70):
    import math
    return [{"time": NOW - (n - i) * 60, "cpu": 0.1 + 0.08 * math.sin(i / 5), "mem": 6e9 + 1e9 * math.sin(i / 9), "maxmem": 8e9,
             "memused": 24e9 + 2e9 * math.sin(i / 7), "memtotal": 64e9} for i in range(n)]

def route(method, path, q, form):
    p = path
    if p == "/access/ticket" and method == "POST":
        if form.get("password") not in ("geheim", "totp:123456") and "tfa-challenge" not in form:
            return 401, None
        return 200, {"ticket": "PVE:root@pam:ABC::sig", "CSRFPreventionToken": "csrf123", "username": "root@pam"}
    if p == "/version": return 200, {"version": "9.0.10", "release": "9.0", "repoid": "deadbeef"}
    if p == "/cluster/resources": return 200, RES
    if p == "/cluster/status": return 200, [{"id": "node/pve1", "type": "node", "name": "pve1", "ip": "192.168.1.10", "online": 1, "local": 1}]
    if p == "/cluster/nextid": return 200, "102"
    if p == "/cluster/tasks": return 200, TASKS
    if p == "/cluster/backup" and method == "GET":
        return 200, [{"id": "backup-1", "schedule": "sun 01:00", "storage": "local", "all": 1, "mode": "snapshot", "enabled": 1, "comment": "Wöchentlich"}]
    if p == "/access/users": return 200, [
        {"userid": "root@pam", "enable": 1, "email": "admin@example.org", "comment": "Built-in Superuser"},
        {"userid": "robert@pve", "enable": 1, "firstname": "Robert", "groups": "admins"}]
    if p == "/access/acl": return 200, [{"path": "/", "type": "user", "ugid": "robert@pve", "roleid": "Administrator", "propagate": 1}]
    if p == "/access/roles": return 200, [{"roleid": r} for r in ["Administrator", "PVEAdmin", "PVEVMUser", "PVEAuditor", "NoAccess"]]
    m = re.match(r"^/nodes/([^/]+)(/.*)?$", p)
    if m:
        node, rest = m.group(1), m.group(2) or ""
        if rest == "/status" and method == "GET":
            return 200, {"cpu": 0.12, "memory": {"total": 64e9, "used": 24e9, "free": 40e9}, "rootfs": {"total": 100e9, "used": 20e9, "free": 80e9},
                         "swap": {"total": 8e9, "used": 0, "free": 8e9}, "uptime": 864000, "loadavg": ["0.52", "0.61", "0.70"],
                         "pveversion": "pve-manager/9.0.10/deadbeef", "kversion": "Linux 6.14.11-2-pve #1 SMP PREEMPT_DYNAMIC",
                         "cpuinfo": {"model": "AMD Ryzen 9 7950X", "cpus": 16, "sockets": 1}}
        if rest == "/rrddata": return 200, rrd()
        if rest == "/storage": return 200, [s for s in STORAGES if not q.get("content") or q["content"][0] in s["content"]]
        sm = re.match(r"^/storage/([^/]+)/content$", rest)
        if sm and method == "GET":
            items = CONTENT.get(sm.group(1), [])
            if q.get("content"): items = [i for i in items if i["content"] == q["content"][0]]
            if q.get("vmid"): items = [i for i in items if str(i.get("vmid")) == q["vmid"][0]]
            return 200, items
        if rest.endswith("/download-url"): return 200, upid(node, "download", form.get("filename", ""))
        if rest == "/query-url-metadata": return 200, {"filename": q["url"][0].rsplit("/", 1)[-1], "size": 658505728, "mimetype": "application/x-iso9660-image"}
        if rest == "/aplinfo" and method == "GET": return 200, [
            {"template": "debian-13-standard_13.1-2_amd64.tar.zst", "section": "system", "os": "debian-13", "version": "13.1-2", "headline": "Debian 13 Trixie (standard)"},
            {"template": "debian-12-standard_12.7-1_amd64.tar.zst", "section": "system", "os": "debian-12", "version": "12.7-1", "headline": "Debian 12 Bookworm (standard)"},
            {"template": "ubuntu-24.04-standard_24.04-2_amd64.tar.zst", "section": "system", "os": "ubuntu-24.04", "version": "24.04-2", "headline": "Ubuntu 24.04 Noble (standard)"},
            {"template": "alpine-3.20-default_20240908_amd64.tar.xz", "section": "system", "os": "alpine-3.20", "version": "3.20", "headline": "Alpine Linux 3.20"}]
        if rest == "/network" and method == "GET": return 200, [
            {"iface": "eth0", "type": "eth", "active": 1, "autostart": 1},
            {"iface": "vmbr0", "type": "bridge", "active": 1, "autostart": 1, "bridge_ports": "eth0", "cidr": "10.77.0.2/24", "gateway": "10.77.0.1"}]
        if rest == "/apt/update" and method == "GET": return 200, [
            {"Package": "pve-manager", "OldVersion": "9.0.9", "Version": "9.0.10", "Title": "Proxmox Virtual Environment Management Tools"}]
        if rest == "/syslog": return 200, [{"n": i, "t": f"Nov 10 14:{i:02d}:00 pve1 pvedaemon[1234]: <root@pam> successful auth for user 'root@pam'"} for i in range(1, 30)]
        tm = re.match(r"^/tasks/([^/]+)/(status|log)$", rest)
        if tm:
            if tm.group(2) == "status": return 200, {"status": "stopped", "exitstatus": "OK", "upid": tm.group(1)}
            return 200, [{"n": 1, "t": "downloading https://example.org/file.iso"}, {"n": 2, "t": "TASK OK"}]
        gm = re.match(r"^/(qemu|lxc)/(\d+)(/.*)?$", rest)
        if gm:
            typ, vmid, sub = gm.group(1), gm.group(2), gm.group(3) or ""
            if sub == "/config" and method == "GET":
                if typ == "qemu" and vmid == "101":
                    return 200, {"name": "debian-test", "memory": "2048", "cores": 2, "sockets": 1, "ostype": "l26", "machine": "q35", "cpu": "x86-64-v2-AES",
                                 "scsi0": "local-lvm:vm-101-disk-0,iothread=1,size=32G", "ide2": "local:iso/debian-13.2.0-amd64-netinst.iso,media=cdrom",
                                 "net0": "virtio=BC:24:11:12:34:56,bridge=vmbr0,firewall=1", "agent": "1", "scsihw": "virtio-scsi-single", "boot": "order=scsi0;ide2;net0"}
                if typ == "qemu":
                    return 200, {"name": "win11-desktop", "memory": "8192", "cores": 4, "sockets": 1, "ostype": "win11", "bios": "ovmf", "machine": "pc-q35-9.0",
                                 "scsi0": "local-lvm:vm-100-disk-0,iothread=1,size=128G", "ide2": "local:iso/Win11_24H2_German_x64.iso,media=cdrom",
                                 "net0": "virtio=BC:24:11:AA:BB:CC,bridge=vmbr0", "onboot": 1, "agent": "1", "description": "Arbeitsplatz"}
                return 200, {"hostname": "debian-ct", "memory": 1024, "cores": 1, "rootfs": "local-lvm:vm-200-disk-0,size=8G", "net0": "name=eth0,bridge=vmbr0,ip=dhcp", "unprivileged": 1, "ostype": "debian"}
            if sub == "/snapshot" and method == "GET":
                return 200, [{"name": "vor_update", "description": "Vor Windows-Update", "snaptime": NOW - 86400 * 3, "vmstate": 0},
                             {"name": "current", "description": "You are here!", "parent": "vor_update"}]
            if sub == "/rrddata": return 200, rrd()
            return 200, upid(node, "qm" + sub.strip("/").replace("/", ""), vmid) if method != "GET" else {}
        if method != "GET": return 200, upid(node, "generic", "")
    if method != "GET": return 200, None
    return 404, None

def intify(o):
    """Proxmox liefert Bytes/Zähler als Ganzzahlen – 64e9 nicht als 64000000000.0 senden."""
    if isinstance(o, float) and o.is_integer() and abs(o) >= 1: return int(o)
    if isinstance(o, list): return [intify(x) for x in o]
    if isinstance(o, dict): return {k: intify(v) for k, v in o.items()}
    return o

class H(BaseHTTPRequestHandler):
    def _handle(self, method):
        u = urlparse(self.path)
        if not u.path.startswith("/api2/json"):
            self.send_response(404); self.end_headers(); return
        p = u.path[len("/api2/json"):]
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n).decode() if n else ""
        form = {k: v[0] for k, v in parse_qs(body).items()}
        if p != "/access/ticket" and "PVEAuthCookie" not in (self.headers.get("Cookie") or "") and "PVEAPIToken" not in (self.headers.get("Authorization") or ""):
            self.send_response(401); self.end_headers(); return
        if method != "GET" and p != "/access/ticket" and self.headers.get("CSRFPreventionToken") != "csrf123" and "PVEAPIToken" not in (self.headers.get("Authorization") or ""):
            self.send_response(401, "invalid csrf token"); self.end_headers(); return
        if method != "GET":
            with open(LOG, "a") as f: f.write(f"{method} {p} {json.dumps(form)}\n")
        code, data = route(method, p, parse_qs(u.query), form)
        data = intify(data)
        out = json.dumps({"data": data}).encode()
        self.send_response(code, "authentication failure" if code == 401 else None)
        self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(out))); self.end_headers()
        self.wfile.write(out)
    def do_GET(self): self._handle("GET")
    def do_POST(self): self._handle("POST")
    def do_PUT(self): self._handle("PUT")
    def do_DELETE(self): self._handle("DELETE")
    def log_message(self, *a): pass

if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8006
    d = os.path.dirname(os.path.abspath(__file__))
    cert = os.path.join(d, "cert.pem")
    if not os.path.exists(cert):
        os.system(f"openssl req -x509 -newkey rsa:2048 -nodes -keyout {d}/key.pem -out {cert} -days 30 -subj /CN=pve1 2>/dev/null")
    srv = ThreadingHTTPServer(("127.0.0.1", port), H)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(cert, os.path.join(d, "key.pem"))
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    print(f"Mock-PVE läuft auf https://127.0.0.1:{port}", flush=True)
    srv.serve_forever()
