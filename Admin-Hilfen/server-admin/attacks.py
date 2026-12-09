# ServerAdmin: Angriffs-Analyse (wird vom Klick-Tool und der Auto-Sperre benutzt)
# Eingabe (stdin): Zeilen "<quelle>\t<logzeile>", quelle = ssh | smtp | imap | web
# Aufruf: python3 attacks.py ui      <stunden> <quellen,komma>
#         python3 attacks.py autoban <stunden> <schwellen> <netz_ips> <netz_summe>
#         <schwellen> = je Quelle eine eigene Grenze, z. B. "ssh=10,smtp=20,imap=20,web=0"
#         (0 oder fehlend = diese Quelle loest nicht aus). Eine IP wird gesperrt, sobald IRGENDEINE
#         Quelle ihre eigene Grenze erreicht.
#         Netzsperre (/24): wenn netz_ips > 0 oder netz_summe > 0 und BEIDE Bedingungen erfuellt sind
#         (Anzahl angreifender IPs im Netz >= netz_ips UND Fehlversuche im Netz gesamt >= netz_summe; 0 = egal)
# Umgebung: SA_WL (Whitelist), SA_PROTECT (geschuetzte IPs/Netze), SA_PERMFILE (Sperrliste)
import collections, datetime as dt, ipaddress, os, re, sys, time

mode = sys.argv[1]
hours = float(sys.argv[2])
thresh = {}  # Quelle -> eigene Grenze (nur autoban)
if mode == 'ui':
    srcs = set(x for x in sys.argv[3].split(',') if x)
    net_ips = net_sum = 0
else:
    for part in sys.argv[3].split(','):
        if '=' in part:
            k, _, v = part.partition('=')
            try:
                n = int(v)
            except ValueError:
                n = 0
            if n > 0:
                thresh[k.strip()] = n
    srcs = set(thresh)
    net_ips = int(sys.argv[4]) if len(sys.argv) > 4 else 0
    net_sum = int(sys.argv[5]) if len(sys.argv) > 5 else 0
now = time.time()
since = now - hours * 3600


def nets(items):
    out = []
    for x in items:
        x = x.strip()
        if not x or x.startswith('#'):
            continue
        try:
            out.append(ipaddress.ip_network(x, strict=False))
        except ValueError:
            pass
    return out


def readwords(path):
    try:
        with open(path) as f:
            return [l.strip() for l in f if l.strip() and not l.lstrip().startswith('#')]
    except OSError:
        return []


WL = nets(os.environ.get('SA_WL', '').split())
# Geschuetzt: interne Netze + Cloudflare (darueber laufen u. a. iCloud Private Relay und WARP - Sperren traefe echte Nutzer)
CLOUDFLARE = ['173.245.48.0/20', '103.21.244.0/22', '103.22.200.0/22', '103.31.4.0/22', '141.101.64.0/18', '108.162.192.0/18',
              '190.93.240.0/20', '188.114.96.0/20', '197.234.240.0/22', '198.41.128.0/17', '162.158.0.0/15', '104.16.0.0/13',
              '104.24.0.0/14', '172.64.0.0/13', '131.0.72.0/22', '2400:cb00::/32', '2606:4700::/32', '2803:f800::/32',
              '2405:b500::/32', '2405:8100::/32', '2a06:98c0::/29', '2c0f:f248::/32']
PROTECT = nets(os.environ.get('SA_PROTECT', '').split()) + nets(
    ['127.0.0.0/8', '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '::1/128', 'fc00::/7', 'fe80::/10'] + CLOUDFLARE)
PERM = nets(readwords(os.environ.get('SA_PERMFILE', '/etc/serveradmin/blocklist.txt')))


def inside(ip, lst):
    return any(ip.version == n.version and ip in n for n in lst)


MON = {m: i for i, m in enumerate(['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'], 1)}
R_ISO = re.compile(r'(\d{4})-(\d\d)-(\d\d)[T ](\d\d):(\d\d):(\d\d)(?:[.,]\d+)?(Z|[+-]\d\d:?\d\d)?')
R_NPM = re.compile(r'\[(\d\d)/(\w{3})/(\d{4}):(\d\d):(\d\d):(\d\d) ([+-]\d{4})\]')
R_SYS = re.compile(r'(\w{3}) +(\d{1,2}) (\d\d):(\d\d):(\d\d)')


def tz_of(z):
    if not z:
        return None
    if z == 'Z':
        return dt.timezone.utc
    z = z.replace(':', '')
    sign = 1 if z[0] == '+' else -1
    return dt.timezone(sign * dt.timedelta(hours=int(z[1:3]), minutes=int(z[3:5])))


def ts(line):
    head = line[:40]
    m = R_ISO.match(head)
    if m:
        y, mo, d, H, M, S, z = m.groups()
        return dt.datetime(int(y), int(mo), int(d), int(H), int(M), int(S), tzinfo=tz_of(z)).timestamp()
    m = R_NPM.match(head)
    if m:
        d, mon, y, H, M, S, z = m.groups()
        return dt.datetime(int(y), MON.get(mon, 1), int(d), int(H), int(M), int(S), tzinfo=tz_of(z)).timestamp()
    m = R_SYS.match(head)
    if m and m.group(1) in MON:
        mon, d, H, M, S = m.groups()
        t = dt.datetime(dt.datetime.now().year, MON[mon], int(d), int(H), int(M), int(S)).timestamp()
        return t - 365 * 86400 if t > now + 86400 else t
    return None


IP = r'([0-9a-fA-F:.]{3,45})'
R_SSH_OK = re.compile(r'Accepted \S+ for \S+ from ' + IP)
R_SSH_FAIL = re.compile(r'Failed (?:password|keyboard-interactive/pam|none) for (?!invalid user )(\S+) from ' + IP)
R_SSH_INV = re.compile(r'Invalid user (\S*) from ' + IP)
R_SSH_PRE = re.compile(r'(?:Connection closed|Disconnected) (?:by|from) (?:authenticating|invalid) user (\S*) ' + IP + r' port \d+ \[preauth\]')
R_SMTP_OK = re.compile(r'client=[^\[\s]*\[' + IP + r'\].*sasl_username=')
R_SMTP_FAIL = re.compile(r'\[' + IP + r'\]: SASL \S+ authentication failed(?:.*sasl_username=(\S+))?')
R_IMAP_OK = re.compile(r'-login: Login: user=<[^>]*>.*?rip=' + IP)
R_IMAP_FAIL = re.compile(r'auth failed, (\d+) attempts?')
R_RIP = re.compile(r'rip=' + IP)
R_USER = re.compile(r'user=<([^>]*)>')
R_WEB = re.compile(r'\] - (\d{3}) \S+ - (\S+) \S+ (\S+) "([^"]*)" \[Client ' + IP + r'\]')
R_PROBE = re.compile(r'(wp-login\.php|xmlrpc\.php|/\.env|/\.git/|phpmyadmin|/cgi-bin/|/boaform|/HNAP1|phpunit|/actuator|/\.aws|/owa/auth|/remote/login|/admin/login|/login\.action|/manager/html|/solr/|/geoserver|/\.DS_Store|/wp-config)', re.I)

stats = collections.defaultdict(lambda: {'ssh': 0, 'sshpre': 0, 'smtp': 0, 'imap': 0, 'web': 0,
                                        'first': None, 'last': None, 'users': collections.Counter()})
ok_ips = set()
nlines = 0

for raw in sys.stdin:
    nlines += 1
    src, _, line = raw.rstrip('\n').partition('\t')
    if src not in srcs:
        continue
    t = ts(line)
    if t is not None and t < since:
        continue

    def hit(ip, kind, n=1, user=None):
        try:
            ipaddress.ip_address(ip)
        except ValueError:
            return
        e = stats[ip]
        e[kind] += n
        if t is not None:
            e['first'] = t if e['first'] is None else min(e['first'], t)
            e['last'] = t if e['last'] is None else max(e['last'], t)
        if user:
            e['users'][user] += n

    if src == 'ssh':
        m = R_SSH_OK.search(line)
        if m:
            ok_ips.add(m.group(1)); continue
        m = R_SSH_FAIL.search(line)
        if m:
            hit(m.group(2), 'ssh', 1, m.group(1)); continue
        m = R_SSH_INV.search(line)
        if m:
            hit(m.group(2), 'ssh', 1, m.group(1) or '(leer)'); continue
        m = R_SSH_PRE.search(line)
        if m:
            hit(m.group(2), 'sshpre', 1, m.group(1))
    elif src == 'smtp':
        m = R_SMTP_OK.search(line)
        if m:
            ok_ips.add(m.group(1)); continue
        m = R_SMTP_FAIL.search(line)
        if m:
            hit(m.group(1), 'smtp', 1, m.group(2))
    elif src == 'imap':
        m = R_IMAP_OK.search(line)
        if m:
            ok_ips.add(m.group(1)); continue
        m = R_IMAP_FAIL.search(line)
        r = R_RIP.search(line)
        if m and r:
            u = R_USER.search(line)
            hit(r.group(1), 'imap', int(m.group(1)), u.group(1) if u else None)
    elif src == 'web':
        m = R_WEB.search(line)
        if m:
            st, meth, host, path, ip = m.groups()
            if st in ('401', '403') or R_PROBE.search(path):
                hit(ip, 'web', 1, host)

rows = []
for ip, e in stats.items():
    ssh = e['ssh'] if e['ssh'] else e['sshpre']
    total = ssh + e['smtp'] + e['imap'] + e['web']
    if total <= 0:
        continue
    a = ipaddress.ip_address(ip)
    net = ipaddress.ip_network(f'{ip}/{24 if a.version == 4 else 64}', strict=False)
    if inside(a, WL):
        status = 'Whitelist'
    elif inside(a, PERM):
        status = 'gesperrt'
    elif ip in ok_ips:
        status = 'Login OK!'
    elif inside(a, PROTECT):
        status = 'geschuetzt'
    else:
        status = ''
    rows.append([ip, total, ssh, e['smtp'], e['imap'], e['web'], e['first'] or 0, e['last'] or 0, net, status, e['users']])

netinfo = collections.defaultdict(lambda: [0, 0])
for r in rows:
    netinfo[r[8]][0] += 1
    netinfo[r[8]][1] += r[1]

rows.sort(key=lambda r: -r[1])

if mode == 'ui':
    print(f'META|{nlines}|{len(rows)}|{sum(r[1] for r in rows)}')
    for r in rows[:3000]:
        users = ','.join(u for u, _ in r[10].most_common(3)).replace('|', '/')
        print('ROW|' + '|'.join(str(x) for x in [r[0], r[1], r[2], r[3], r[4], r[5], int(r[6]), int(r[7]), r[8], netinfo[r[8]][0], netinfo[r[8]][1], users, r[9]]))
else:
    done = set()
    for r in rows:
        if r[9] != '':
            continue
        counts = {'ssh': r[2], 'smtp': r[3], 'imap': r[4], 'web': r[5]}
        hit = [s for s, t in thresh.items() if counts.get(s, 0) >= t]
        if hit:
            why = ' '.join(f'{s}={counts[s]}>={thresh[s]}' for s in hit)
            print(f'BAN|{r[0]}|{r[1]}|{why} (ssh={r[2]} smtp={r[3]} imap={r[4]} web={r[5]})')
            done.add(r[0])
    if net_ips > 0 or net_sum > 0:
        for net, (cnt, tot) in netinfo.items():
            if net.version != 4 or cnt < max(net_ips, 1) or tot < net_sum:
                continue
            members = [r for r in rows if r[8] == net]
            if any(r[9] in ('Whitelist', 'Login OK!', 'geschuetzt') for r in members):
                continue
            if any(net.overlaps(n) for n in WL + PROTECT if n.version == 4):
                continue
            if any(net.subnet_of(n) for n in PERM if n.version == 4):
                continue
            print(f'BANNET|{net}|{tot}|{cnt} IP(s) im Netz')
