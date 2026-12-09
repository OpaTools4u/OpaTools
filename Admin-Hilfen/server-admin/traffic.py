#!/usr/bin/env python3
# ServerAdmin Traffic-Collector
# Zeichnet die Traffic-Verursacher historisch auf:
#   - pro Container   (Deltas aus "docker stats" NetIO)
#   - pro Gegenstelle (Deltas aus conntrack-Byte-Zaehlern, nur oeffentliche IPs)
# Der Gesamtverlauf (pro Stunde/Tag/Monat) kommt separat von vnstat.
#
# Modi:
#   sample            -> misst die Deltas seit dem letzten Lauf, schreibt sie nach SQLite (als root per Timer)
#   report <stunden>  -> aggregiert die Top-Verursacher im Zeitraum, Pipe-Ausgabe fuer das Tool
#   init              -> legt die Datenbank an
import ipaddress
import json
import os
import re
import sqlite3
import subprocess
import sys
import time

DIR = os.environ.get('SA_TRAFFIC_DIR', '/var/lib/serveradmin')   # Env nur fuer Tests
DB = os.path.join(DIR, 'traffic.db')
ST_C = os.path.join(DIR, 'state_container.json')
ST_F = os.path.join(DIR, 'state_flows.json')
RETENTION_DAYS = 120          # aeltere Messungen werden geloescht
MIN_REMOTE = 200 * 1024       # Gegenstellen-Deltas unter 200 KB pro Lauf nicht speichern (haelt die DB klein)


def db():
    os.makedirs(DIR, exist_ok=True)
    c = sqlite3.connect(DB, timeout=30)
    c.execute('CREATE TABLE IF NOT EXISTS csample(ts INT, name TEXT, rx INT, tx INT)')
    c.execute('CREATE TABLE IF NOT EXISTS rsample(ts INT, ip TEXT, rx INT, tx INT)')
    c.execute('CREATE INDEX IF NOT EXISTS i_c ON csample(ts)')
    c.execute('CREATE INDEX IF NOT EXISTS i_r ON rsample(ts)')
    return c


def load_state(p):
    try:
        with open(p) as f:
            return json.load(f)
    except Exception:
        return {}


def save_state(p, d):
    tmp = p + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(d, f)
    os.replace(tmp, p)


def local_ips():
    ips = set()
    try:
        out = subprocess.run(['ip', '-o', 'addr'], capture_output=True, text=True, timeout=10).stdout
        for m in re.finditer(r'inet6?\s+([0-9a-fA-F:.]+)/', out):
            ips.add(m.group(1))
    except Exception:
        pass
    return ips


def is_remote(ip, ours):
    if ip in ours:
        return False
    try:
        return ipaddress.ip_address(ip).is_global
    except ValueError:
        return False


def delta(cur, prev):
    # Zaehler kann bei Container-/Flow-Neustart zurueckspringen -> dann aktuellen Wert als Delta nehmen
    d = cur - prev if cur >= prev else cur
    return d if d > 0 else 0


def read_netdev(pid):
    # rohe Byte-Zaehler der Container-Schnittstellen (praezise, nicht gerundet wie "docker stats")
    rx = tx = 0
    try:
        with open('/proc/%s/net/dev' % pid) as f:
            for line in f:
                if ':' not in line:
                    continue
                name, rest = line.split(':', 1)
                if name.strip() == 'lo':
                    continue
                fld = rest.split()
                if len(fld) >= 9:
                    rx += int(fld[0])   # Container empfaengt
                    tx += int(fld[8])   # Container sendet
    except Exception:
        return None
    return rx, tx


def sample_containers(conn, now):
    try:
        ids = subprocess.run(['docker', 'ps', '-q'], capture_output=True, text=True, timeout=30).stdout.split()
    except Exception:
        return
    if not ids:
        save_state(ST_C, {})
        return
    try:
        out = subprocess.run(['docker', 'inspect', '-f', '{{.Name}}|{{.State.Pid}}'] + ids,
                             capture_output=True, text=True, timeout=30).stdout
    except Exception:
        return
    prev = load_state(ST_C)
    cur = {}
    rows = []
    for line in out.splitlines():
        if '|' not in line:
            continue
        name, pid = line.rsplit('|', 1)
        name = name.strip().lstrip('/')
        if not pid.strip().isdigit() or pid.strip() == '0':
            continue
        nd = read_netdev(pid.strip())
        if nd is None:
            continue
        rx, tx = nd
        cur[name] = [rx, tx]
        if name not in prev:
            continue   # erste Sichtung: nur Basislinie setzen
        drx, dtx = delta(rx, prev[name][0]), delta(tx, prev[name][1])
        if drx or dtx:
            rows.append((now, name, drx, dtx))
    if rows:
        conn.executemany('INSERT INTO csample VALUES(?,?,?,?)', rows)
    save_state(ST_C, cur)


def sample_remotes(conn, now):
    try:
        out = subprocess.run(['conntrack', '-L'], capture_output=True, text=True, timeout=60).stdout
    except Exception:
        return   # conntrack-tools nicht installiert / kein Zugriff
    ours = local_ips()
    prev = load_state(ST_F)
    cur = {}
    agg = {}
    for line in out.splitlines():
        srcs = re.findall(r'\bsrc=(\S+)', line)
        dsts = re.findall(r'\bdst=(\S+)', line)
        bys = re.findall(r'\bbytes=(\d+)', line)
        sports = re.findall(r'\bsport=(\d+)', line)
        dports = re.findall(r'\bdport=(\d+)', line)
        if len(srcs) < 1 or len(dsts) < 1 or len(bys) < 2:
            continue   # keine Byte-Zaehler (nf_conntrack_acct aus?) -> ueberspringen
        osrc, odst = srcs[0], dsts[0]
        obytes, rbytes = int(bys[0]), int(bys[1])
        proto = line.split(None, 1)[0]
        key = '%s|%s|%s|%s|%s' % (proto, osrc, sports[0] if sports else '', odst, dports[0] if dports else '')
        cur[key] = [obytes, rbytes]
        dob, drb = delta(obytes, prev.get(key, [0, 0])[0]), delta(rbytes, prev.get(key, [0, 0])[1])
        if not dob and not drb:
            continue
        if is_remote(odst, ours):        # ausgehend: wir -> odst
            ip, rx, tx = odst, drb, dob
        elif is_remote(osrc, ours):      # eingehend: osrc -> wir
            ip, rx, tx = osrc, dob, drb
        else:
            continue                     # rein internes/privates Flow
        a = agg.setdefault(ip, [0, 0])
        a[0] += rx
        a[1] += tx
    rows = [(now, ip, v[0], v[1]) for ip, v in agg.items() if (v[0] + v[1]) >= MIN_REMOTE]
    if rows:
        conn.executemany('INSERT INTO rsample VALUES(?,?,?,?)', rows)
    save_state(ST_F, cur)


def prune(conn, now):
    cut = now - RETENTION_DAYS * 86400
    conn.execute('DELETE FROM csample WHERE ts < ?', (cut,))
    conn.execute('DELETE FROM rsample WHERE ts < ?', (cut,))


def cmd_sample():
    now = int(time.time())
    conn = db()
    try:
        sample_containers(conn, now)
        sample_remotes(conn, now)
        prune(conn, now)
        conn.commit()
    finally:
        conn.close()


def cmd_report(hours):
    try:
        hours = int(hours)
    except (TypeError, ValueError):
        hours = 24
    now = int(time.time())
    cut = now - hours * 3600
    if not os.path.exists(DB):
        print('M|0|0|0')
        return
    conn = sqlite3.connect(DB, timeout=30)
    r = conn.execute('SELECT MIN(ts), MAX(ts) FROM csample').fetchone()
    first, last = (r[0] or 0), (r[1] or 0)
    nwin = conn.execute('SELECT COUNT(DISTINCT ts) FROM csample WHERE ts>=?', (cut,)).fetchone()[0]
    print('M|%d|%d|%d' % (first, last, nwin))
    for name, rx, tx in conn.execute(
            'SELECT name, SUM(rx), SUM(tx) FROM csample WHERE ts>=? GROUP BY name '
            'ORDER BY SUM(rx)+SUM(tx) DESC LIMIT 60', (cut,)):
        print('C|%s|%d|%d' % (name, rx or 0, tx or 0))
    for ip, rx, tx in conn.execute(
            'SELECT ip, SUM(rx), SUM(tx) FROM rsample WHERE ts>=? GROUP BY ip '
            'ORDER BY SUM(rx)+SUM(tx) DESC LIMIT 60', (cut,)):
        print('R|%s|%d|%d' % (ip, rx or 0, tx or 0))
    conn.close()


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ''
    if mode == 'sample':
        cmd_sample()
    elif mode == 'report':
        cmd_report(sys.argv[2] if len(sys.argv) > 2 else 24)
    elif mode == 'init':
        db().close()
    else:
        print('usage: traffic.py sample | report <hours> | init')


if __name__ == '__main__':
    main()
