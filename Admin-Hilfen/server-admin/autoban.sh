#!/bin/bash
# ServerAdmin Auto-Sperre – laeuft als root per systemd-Timer (serveradmin-autoban.timer)
# Konfiguration: /etc/serveradmin/autoban.conf   Protokoll: /var/log/serveradmin-autoban.log
CONF=/etc/serveradmin/autoban.conf
LOG=/var/log/serveradmin-autoban.log
PL=/etc/serveradmin/blocklist.txt
PN=/etc/serveradmin/blocklist.nft
LIB=/usr/local/lib/serveradmin
[ -f "$CONF" ] && . "$CONF"
[ "${ENABLED:-0}" = 1 ] || exit 0
[ -f "$PL" ] || exit 0
exec 9>/run/serveradmin-autoban.lock; flock -n 9 || exit 0

JR=journalctl
CAPS=""; MC_P=""; NPM=""
if command -v docker >/dev/null 2>&1 && docker ps >/dev/null 2>&1; then
  CAPS="docker"
  MC_P=$(docker ps --filter label=com.docker.compose.service=postfix-mailcow --format '{{.Label "com.docker.compose.project"}}' | head -n 1)
  [ -n "$MC_P" ] && CAPS="$CAPS mailcow"
  NPM=$(docker ps --format '{{.Names}}|{{.Image}}' | awk -F'|' '$2 ~ /nginx-proxy-manager/ {print $1; exit}')
fi
has(){ case " $CAPS " in *" $1 "*) return 0;; esac; return 1; }
mc(){ docker ps -a --filter "label=com.docker.compose.project=$MC_P" --filter "label=com.docker.compose.service=$1-mailcow" --format '{{.Names}}' | head -n 1; }
. "$LIB/collect.sh"

f2bwl=/etc/fail2ban/jail.d/zz-serveradmin-whitelist.local
WL="$( [ -f $f2bwl ] && sed -n 's/^ignoreip *= *//p' $f2bwl )"
has mailcow && WL="$WL $(docker exec "$(mc redis)" sh -c 'redis-cli -a "$REDISPASS" --no-auth-warning HKEYS F2B_WHITELIST' 2>/dev/null)"
PROTECT="$(hostname -I 2>/dev/null) ${PROTECT_EXTRA:-}"
# Grenze je Quelle; alte Konfigurationen (THRESHOLD + SOURCES) werden umgesetzt
SPEC=""; SRC=""
addsrc(){ [ "${2:-0}" -gt 0 ] 2>/dev/null && { SPEC="${SPEC:+$SPEC,}$1=$2"; SRC="$SRC $1"; }; }
if [ -n "${THRESH_SSH:-}${THRESH_SMTP:-}${THRESH_IMAP:-}${THRESH_WEB:-}" ]; then
  addsrc ssh "${THRESH_SSH:-0}"; addsrc smtp "${THRESH_SMTP:-0}"; addsrc imap "${THRESH_IMAP:-0}"; addsrc web "${THRESH_WEB:-0}"
else
  for s in ${SOURCES:-ssh smtp imap}; do addsrc "$s" "${THRESHOLD:-20}"; done
fi
[ -z "$SPEC" ] && exit 0
res=$(sa_collect "${WINDOW_HOURS:-24}" "$SRC" |
      SA_WL="$WL" SA_PROTECT="$PROTECT" SA_PERMFILE="$PL" python3 "$LIB/attacks.py" autoban "${WINDOW_HOURS:-24}" "$SPEC" "${NET24_IPS:-0}" "${NET24_SUM:-0}")
new=$(printf '%s\n' "$res" | awk -F'|' '$1=="BAN"||$1=="BANNET"{print $2}')
[ -z "$new" ] && exit 0

perm=$(grep -vE '^[[:space:]]*(#|$)' "$PL")
all=$(printf '%s\n%s\n' "$perm" "$new" | grep -v '^$' | sort -u)
[ "$all" = "$(printf '%s\n' "$perm" | grep -v '^$' | sort -u)" ] && exit 0
v4=$(printf '%s\n' "$all" | grep -v ':' | paste -sd, -)
v6=$(printf '%s\n' "$all" | grep ':' | paste -sd, -)
e4=""; [ -n "$v4" ] && e4=" elements = { $v4 };"
e6=""; [ -n "$v6" ] && e6=" elements = { $v6 };"
tmp=$(mktemp)
{
  echo "# Verwaltet von ServerAdmin ($(date '+%Y-%m-%d %H:%M'), Auto-Sperre) - bitte ueber das Tool aendern"
  echo "table inet serveradmin"
  echo "delete table inet serveradmin"
  echo "table inet serveradmin {"
  echo "  set block4 { type ipv4_addr; flags interval; auto-merge;$e4 }"
  echo "  set block6 { type ipv6_addr; flags interval; auto-merge;$e6 }"
  echo "  chain pre { type filter hook prerouting priority -300; policy accept; ip saddr @block4 counter drop; ip6 saddr @block6 counter drop; }"
  echo "}"
} > "$tmp"
if nft -c -f "$tmp" 2>/dev/null && cp "$tmp" "$PN" && nft -f "$PN"; then
  { echo "# Permanente Sperrliste (ServerAdmin) - bitte ueber das Tool aendern"; printf '%s\n' "$all"; } > "$PL"
  printf '%s\n' "$res" | awk -F'|' -v d="$(date '+%Y-%m-%d %H:%M:%S')" '$1=="BAN"{print d" gesperrt "$2"  ("$3" Versuche: "$4")"} $1=="BANNET"{print d" gesperrt "$2"  ("$3" Versuche, "$4")"}' >> "$LOG"
else
  echo "$(date '+%Y-%m-%d %H:%M:%S') FEHLER: Firewall-Regel konnte nicht geladen werden" >> "$LOG"
fi
rm -f "$tmp"
