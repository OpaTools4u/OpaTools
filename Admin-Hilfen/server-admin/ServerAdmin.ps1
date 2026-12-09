#Requires -Version 7
<#
  ServerAdmin – Klick-Tool fuer mehrere Linux-Server (Windows, PowerShell 7)

  Start:   Doppelklick auf "ServerAdmin starten.cmd" -> Server auswaehlen
  Test:    pwsh -File ServerAdmin.ps1 -Server <alias> -Run Health   (eine Aktion ohne Fenster)
           pwsh -File ServerAdmin.ps1 -Server <alias> -Run Detect   (zeigt, was erkannt wurde)
           pwsh -File ServerAdmin.ps1 -Server <alias> -SelfTest     (Fenster-Selbsttest, Protokoll in %TEMP%)

  Server stehen in servers.json (neben diesem Skript). Zugang per SSH-Alias aus ~/.ssh/config.
  Beim Verbinden wird erkannt, was installiert ist (Docker, Mailcow, NPM, nginx, Apache, Postfix,
  Horde, fail2ban, nftables ...). Buttons, die auf dem Server keinen Sinn ergeben, sind ausgegraut.
  Bedienungsanleitung: ServerAdmin-Anleitung.pdf
  (c) 2026 Robert Hecker – Nutzungsbedingungen siehe LIZENZ.txt. Keine Gewaehrleistung.
#>
param([string]$Run, [string]$Server, [string]$Domain = '', [string[]]$Actions, [switch]$SelfTest,
      [string]$Screenshots, [switch]$Anonymize)

$ErrorActionPreference = 'Stop'
$ToolVersion = '2.3 (25.11.2026)'
$ToolDir     = $PSScriptRoot
$ServersFile = Join-Path $ToolDir 'servers.json'
$SshConfig   = Join-Path $HOME '.ssh\config'
# SSH-Schluessel fuer ServerAdmin: vorhandener alter Name wird weiter benutzt, sonst ein eigener
$KeyFile     = if (Test-Path (Join-Path $HOME '.ssh\claude_mss')) { Join-Path $HOME '.ssh\claude_mss' } else { Join-Path $HOME '.ssh\serveradmin_ed25519' }

# ---------------------------------------------------------------------------
# Server-Profile
# ---------------------------------------------------------------------------
function Get-Servers {
    if (-not (Test-Path $ServersFile)) { return @() }
    return @(Get-Content $ServersFile -Raw | ConvertFrom-Json | Where-Object { $_ })
}
function Save-Servers($List) { ConvertTo-Json @($List) -Depth 3 | Set-Content $ServersFile -Encoding utf8 }

function Get-SshAliases {
    if (-not (Test-Path $SshConfig)) { return @() }
    return @(Get-Content $SshConfig | ForEach-Object { if ($_ -match '^\s*Host\s+(.+)$') { $Matches[1].Split(' ', [StringSplitOptions]::RemoveEmptyEntries) } } | Where-Object { $_ -notmatch '[*?]' })
}

# ---------------------------------------------------------------------------
# SSH-Ausfuehrung
# ---------------------------------------------------------------------------
$script:HostAlias = $null

function New-SshProcess([string]$Alias) {
    $psi = [System.Diagnostics.ProcessStartInfo]::new('ssh')
    foreach ($a in @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', $Alias, 'bash -s')) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardInputEncoding = [System.Text.UTF8Encoding]::new($false)
    return [System.Diagnostics.Process]::Start($psi)
}

function Invoke-RemoteSync([string]$Script, [string]$Alias = $script:HostAlias) {
    $p = New-SshProcess $Alias
    $p.StandardInput.Write($Script.Replace("`r`n", "`n")); $p.StandardInput.Close()
    $errTask = $p.StandardError.ReadToEndAsync()
    $stdout = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    return @(($stdout + $errTask.Result) -split "`r?`n" | Where-Object { $_ -ne '' })
}

# ---------------------------------------------------------------------------
# Erkennung: was laeuft auf dem Server?
# ---------------------------------------------------------------------------
$DetectScript = @'
echo "USER=$(id -un)"
c=""
if [ "$(id -u)" = 0 ]; then echo "ROOT=1"; c="root sudo"; elif sudo -n true 2>/dev/null; then c="sudo"; fi
. /etc/os-release 2>/dev/null; echo "OS=${PRETTY_NAME:-unbekannt}"
echo "HOSTNAME=$(hostname -f 2>/dev/null || hostname)"
if command -v apt-get >/dev/null 2>&1; then echo "PKG=apt"; elif command -v dnf >/dev/null 2>&1; then echo "PKG=dnf"; elif command -v yum >/dev/null 2>&1; then echo "PKG=yum"; fi
echo "EXTIP=$(curl -4 -s -m 5 https://api.ipify.org 2>/dev/null)"
DM=""
if command -v docker >/dev/null 2>&1; then
  if docker ps >/dev/null 2>&1; then DM=direct; elif sudo -n docker ps >/dev/null 2>&1; then DM=sudo; fi
fi
if [ -n "$DM" ]; then
  echo "DOCKER_MODE=$DM"; c="$c docker"
  if [ "$DM" = sudo ]; then dk="sudo -n docker"; else dk="docker"; fi
  npm=$($dk ps --format '{{.Names}}|{{.Image}}' | awk -F'|' '$2 ~ /nginx-proxy-manager/ {print $1; exit}')
  if [ -n "$npm" ]; then
    echo "NPM=$npm"; c="$c npm"
    echo "NPM_NET=$($dk inspect "$npm" -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' | awk '{print $1}')"
  fi
  mcl=$($dk ps -a --filter label=com.docker.compose.service=postfix-mailcow --format '{{.Label "com.docker.compose.project.working_dir"}}|{{.Label "com.docker.compose.project"}}' | head -n 1)
  if [ -n "$mcl" ]; then echo "MAILCOW_DIR=${mcl%%|*}"; echo "MAILCOW_PROJECT=${mcl##*|}"; c="$c mailcow"; fi
  sr=$($dk ps -a --format '{{.Label "com.docker.compose.project.working_dir"}}' | grep -v '^$' | xargs -r -n1 dirname | sort | uniq -c | sort -rn | awk 'NR==1{print $2}')
  echo "STACK_ROOT=${sr:-/opt/docker}"
fi
svcs=""
for s in nginx apache2 httpd postfix dovecot exim exim4 fail2ban ufw mariadb mysql mysqld; do systemctl is-active --quiet "$s" 2>/dev/null && svcs="$svcs $s"; done
svcs="$svcs $(systemctl list-units --type=service --state=running --no-legend 2>/dev/null | awk '{print $1}' | grep -E '^php[0-9.]*-fpm\.service$' | sed 's/\.service$//' | tr '\n' ' ')"
echo "SERVICES=$(echo $svcs)"
for s in $svcs; do case $s in nginx) c="$c nginx";; apache2|httpd) c="$c apache";; postfix) c="$c postfix";; dovecot) c="$c dovecot";; exim|exim4) c="$c exim";; fail2ban) c="$c fail2ban";; ufw) c="$c ufw";; esac; done
{ command -v nft >/dev/null 2>&1 || [ -x /usr/sbin/nft ]; } && c="$c nft"
command -v certbot >/dev/null 2>&1 && c="$c certbot"
if [ -d /usr/share/horde ] || [ -d /var/www/horde ] || [ -d /usr/share/php/Horde ] || [ -d /etc/horde ] || [ -d /usr/share/psa-horde ]; then c="$c horde"; fi
{ [ -d /usr/share/roundcube ] || [ -d /var/lib/roundcube ] || [ -d /opt/roundcube ]; } && c="$c roundcube"
[ -d /usr/local/psa ] && echo "PANEL=Plesk"
[ -d /usr/local/ispconfig ] && echo "PANEL=ISPConfig"
[ -f /etc/serveradmin/blocklist.txt ] && c="$c permlist"
echo "CAPS=$(echo $c)"
'@

$script:Caps = @{}
$script:CapList = @()
$script:ServerIp = ''
$script:Profile = $null

function Connect-Server($Profile) {
    $script:Profile = $Profile
    $script:HostAlias = $Profile.Alias
    $lines = Invoke-RemoteSync $DetectScript $Profile.Alias
    $caps = @{}
    foreach ($l in $lines) { if ($l -match '^([A-Z_]+)=(.*)$') { $caps[$Matches[1]] = $Matches[2].Trim() } }
    if (-not $caps.ContainsKey('CAPS')) { return @{ Ok = $false; Output = ($lines -join "`n") } }
    $script:Caps = $caps
    $script:CapList = @($caps.CAPS.Split(' ', [StringSplitOptions]::RemoveEmptyEntries))
    $script:ServerIp = if ($Profile.Ip) { $Profile.Ip } elseif ($caps.EXTIP) { $caps.EXTIP } else { '' }
    return @{ Ok = $true }
}

function Test-Cap([string[]]$Need) { foreach ($n in $Need) { if ($n -like '*|*') { if (-not ($n.Split('|') | Where-Object { $script:CapList -contains $_ })) { return $false } } elseif ($script:CapList -notcontains $n) { return $false } }; return $true }

function Q([string]$v) { "'" + $v.Replace("'", "'\''") + "'" }

$PreludeStatic = @'
has(){ case " $CAPS " in *" $1 "*) return 0;; esac; return 1; }
if [ "$DOCKER_MODE" = sudo ]; then DOCKER_BIN=$(type -P docker); docker(){ sudo -n "$DOCKER_BIN" "$@"; }; fi
mc(){ docker ps -a --filter "label=com.docker.compose.project=$MC_P" --filter "label=com.docker.compose.service=$1-mailcow" --format '{{.Names}}' | head -n 1; }
mcredis(){ docker exec "$(mc redis)" sh -c "redis-cli -a \"\$REDISPASS\" --no-auth-warning $*" 2>/dev/null; }
pkgupd(){ case "$PKG" in apt) apt list --upgradable 2>/dev/null | tail -n +2 ;; dnf|yum) $PKG -q check-update 2>/dev/null | grep -E '^[A-Za-z0-9]' ;; esac; }
reboot_needed(){ [ -f /var/run/reboot-required ] && return 0; command -v needs-restarting >/dev/null 2>&1 && ! needs-restarting -r >/dev/null 2>&1 && return 0; return 1; }
certnames(){
  {
    if [ -n "$NPM" ]; then docker exec "$NPM" sh -c 'for d in /etc/letsencrypt/live/npm-*/; do openssl x509 -in $d/cert.pem -noout -ext subjectAltName 2>/dev/null | tail -n 1; done' 2>/dev/null | sed 's/DNS://g; s/,/ /g'; fi
    grep -RhsE '^[[:space:]]*server_name[[:space:]]' /etc/nginx/sites-enabled /etc/nginx/conf.d 2>/dev/null | sed -E 's/^[[:space:]]*server_name[[:space:]]+//; s/;.*//'
    grep -RhsiE '^[[:space:]]*Server(Name|Alias)[[:space:]]' /etc/apache2/sites-enabled /etc/httpd/conf.d /etc/httpd/conf 2>/dev/null | sed -E 's/^[[:space:]]*[A-Za-z]+[[:space:]]+//'
    [ -n "$MC_DIR" ] && sed -n 's/^MAILCOW_HOSTNAME=//p' "$MC_DIR/mailcow.conf" 2>/dev/null
  } | tr ' \t' '\n\n' | sed 's/:[0-9]*$//' | grep -E '^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$' | grep -viE '(^localhost|\.local$|\.localdomain$|\.internal$)' | sort -u
}
certscan(){
  now=$(date +%s)
  for h in $(certnames); do
    pem=$(echo | timeout 6 openssl s_client -connect 127.0.0.1:443 -servername "$h" 2>/dev/null | openssl x509 2>/dev/null)
    if [ -z "$pem" ]; then echo "?|$h|keine Antwort auf Port 443|"; continue; fi
    e=$(echo "$pem" | openssl x509 -noout -enddate | cut -d= -f2)
    d=$(( ( $(date -d "$e" +%s) - now ) / 86400 ))
    if echo "$pem" | openssl x509 -noout -checkhost "$h" 2>/dev/null | grep -q 'does match'; then st=ok; else st="Zertifikat passt nicht zum Namen"; fi
    echo "$d|$h|$st|$e"
  done
}
'@

function Get-Prelude {
    $c = $script:Caps
    $sudo = if ($c.ROOT -eq '1') { '' } else { 'sudo -n' }
    $lines = @(
        'CAPS=' + (Q $c.CAPS)
        'SUDO=' + (Q $sudo)
        'PKG=' + (Q $c.PKG)
        'DOCKER_MODE=' + (Q $c.DOCKER_MODE)
        'MC_DIR=' + (Q $c.MAILCOW_DIR)
        'MC_P=' + (Q $c.MAILCOW_PROJECT)
        'NPM=' + (Q $c.NPM)
        'NPM_NET=' + (Q $c.NPM_NET)
        'STACK_ROOT=' + (Q $(if ($c.STACK_ROOT) { $c.STACK_ROOT } else { '/opt/docker' }))
        'SERVER_IP=' + (Q $script:ServerIp)
    )
    return ($lines -join "`n") + "`n" + $PreludeStatic.Replace("`r`n", "`n") + "`n"
}

# ---------------------------------------------------------------------------
# Remote-Skripte (bash). Platzhalter __X__ werden vorher durch geprueften Text ersetzt.
# Im Prelude stehen: CAPS, SUDO, PKG, MC_DIR, MC_P, NPM, NPM_NET, STACK_ROOT, SERVER_IP,
# sowie has(), mc(), mcredis(), pkgupd(), reboot_needed(), certscan().
# ---------------------------------------------------------------------------
$RemoteScripts = [ordered]@{}

$RemoteScripts.Health = @'
. /etc/os-release 2>/dev/null
echo "== System =="
echo "$(hostname) | ${PRETTY_NAME:-?} | Kernel $(uname -r)"
echo "Laufzeit: $(uptime -p)"
echo "Last: $(cut -d' ' -f1-3 /proc/loadavg)   (CPUs: $(nproc))"
reboot_needed && echo "!! NEUSTART ERFORDERLICH" || echo "OK  kein Neustart noetig"
echo; echo "== Speicher =="
free -h | head -2
echo
df -h -x tmpfs -x devtmpfs -x squashfs -x overlay 2>/dev/null
echo; echo "== Updates =="
n=$(pkgupd | wc -l)
[ "$n" -gt 0 ] && echo "!! $n Pakete aktualisierbar" || echo "OK  System aktuell"
echo; echo "== Systemdienste =="
f=$(systemctl --failed --no-legend 2>/dev/null | wc -l)
[ "$f" -gt 0 ] && { echo "!! $f fehlgeschlagen:"; systemctl --failed --no-legend; } || echo "OK  keine fehlgeschlagenen Dienste"
for s in nginx apache2 httpd postfix dovecot exim4 fail2ban mariadb mysql clamav-daemon clamav-freshclam amavis rspamd spamd spamassassin; do
  systemctl list-unit-files "$s.service" --no-legend 2>/dev/null | grep -q enabled || continue
  st=$(systemctl is-active "$s" 2>/dev/null); [ "$st" = active ] && echo "OK  $s" || echo "!!  $s: $st"
done
# Dienste, die staendig neu starten (Absturzschleife), letzte 15 Minuten
journalctl --since -15min -q -o cat _COMM=systemd 2>/dev/null | grep -oE '^Started [^ ]+\.service' | sed 's/^Started //' | grep -vE '^(user@|getty@|session-|run-|systemd-|apt-|man-db|logrotate|fstrim|motd|update-notifier)' | sort | uniq -c | awk '$1>=5 {printf "!!  %s startet staendig neu (%d-mal in 15 min) – Absturzschleife?\n", $2, $1}'
if has docker; then
  echo; echo "== Container =="
  echo "laufend: $(docker ps -q | wc -l) / gesamt: $(docker ps -aq | wc -l)"
  docker ps -a --format '{{.Names}}|{{.Status}}' | grep -v '|Up ' | sed 's/^/!! nicht aktiv: /;s/|/  /'
  docker ps --format '{{.Names}}|{{.Status}}' | grep -E 'unhealthy|Restarting' | sed 's/^/!! /;s/|/  /'
fi
echo; echo "== Top-CPU (aktuell) =="
top -b -n 2 -d 1 -o %CPU | awk '/^top -/{n++} n==2 && /^ *PID/{h=1; print; next} n==2 && h && c<5 {print; c++}' | awk '{printf "%-8s %6s %6s  %s\n", $2, $9, $10, $12}'
echo; echo "== Zertifikate (< 14 Tage oder fehlerhaft) =="
warn=0
while IFS='|' read -r d h st e; do
  [ -z "$h" ] && continue
  if [ "$d" = "?" ]; then continue; fi
  if [ "$d" -lt 14 ] || [ "$st" != ok ]; then echo "!! $h: noch $d Tage ($st)"; warn=1; fi
done <<< "$(certscan)"
[ $warn -eq 0 ] && echo "OK  alle gefundenen Zertifikate gueltig und > 14 Tage"
exit 0
'@

$RemoteScripts.Updates = @'
echo "== Aktualisierbare Pakete =="
pkgupd
echo
reboot_needed && { echo "!! Neustart erforderlich"; cat /var/run/reboot-required.pkgs 2>/dev/null; } || echo "Kein Neustart noetig"
echo; echo "== Letzte Paket-Laeufe =="
if [ "$PKG" = apt ]; then grep -h -A1 "Start-Date" /var/log/apt/history.log 2>/dev/null | grep -E 'Start-Date|Commandline' | tail -n 6
else $PKG history 2>/dev/null | head -n 8; fi
exit 0
'@

$RemoteScripts.AppUpdates = @'
if has mailcow; then
  echo "== Mailcow =="
  loc=$(sed -n 's/.*MAILCOW_GIT_VERSION="\([^"]*\)".*/\1/p' "$MC_DIR/data/web/inc/app_info.inc.php" 2>/dev/null)
  rel=$(curl -s -m 10 https://api.github.com/repos/mailcow/mailcow-dockerized/releases/latest | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p')
  if [ -z "$rel" ]; then echo "??   installiert ${loc:-?} – neueste Version nicht abfragbar"
  elif [ "$loc" = "$rel" ]; then echo "OK   $loc ist aktuell"
  else echo "UPD  installiert $loc  ->  neu: $rel   (Tab 'Zertifikate & Mail' > Mailcow aktualisieren)"; fi
  echo
fi
if has docker; then
  echo "== Container-Images (Vergleich mit Registry, ohne Download) =="
  printf "%-4s %-45s %-12s %s\n" "" "Image" "Projekt" "Status"
  upd=0
  stale=0
  while IFS='|' read -r img proj runid; do
    [ -z "$img" ] && continue
    ref="$img"; last="${ref##*/}"; [[ "$last" != *:* ]] && ref="$ref:latest"
    repo="${ref%:*}"
    local_d=$(docker image inspect "$img" --format '{{range .RepoDigests}}{{println .}}{{end}}' 2>/dev/null | grep -m1 -F "${repo#docker.io/}@" | sed 's/.*@//')
    remote_d=$(timeout 20 docker buildx imagetools inspect "$ref" 2>/dev/null | awk '/^Digest:/{print $2; exit}')
    created=$(docker image inspect "$img" --format '{{.Created}}' 2>/dev/null | cut -c1-10)
    localid=$(docker image inspect "$img" --format '{{.Id}}' 2>/dev/null)
    if [ -n "$localid" ] && [ "$runid" != "$localid" ]; then st="NEU"; msg="neues Image geladen, Container laeuft noch mit dem alten -> 'Projekt aktualisieren'"; stale=$((stale+1))
    elif [ -z "$remote_d" ]; then st="--"; msg="nicht vergleichbar (lokal gebaut oder buildx fehlt)"
    elif [ "$remote_d" = "$local_d" ]; then st="OK"; msg="aktuell (Image vom $created)"
    else st="UPD"; msg="Update verfuegbar (lokal vom $created)"; upd=$((upd+1)); fi
    printf "%-4s %-45s %-12s %s\n" "$st" "$img" "$proj" "$msg"
  done <<< "$(docker ps -q | xargs -r docker inspect --format '{{.Config.Image}}|{{index .Config.Labels "com.docker.compose.project"}}|{{.Image}}' | sort -u | grep -v "|${MC_P:-__none__}|")"
  [ "$stale" -gt 0 ] && echo "$stale Container laufen noch mit einem alten Image (Status NEU)."
  echo "$upd Image(s) mit Update. Aktualisieren: Tab 'Container' > Container waehlen > 'Projekt aktualisieren'."
  echo
fi
echo "== Installierte Server-Programme (Pakete) =="
PAT='^(nginx|nginx-core|nginx-full|apache2|httpd|postfix|dovecot-core|dovecot|exim4-daemon-heavy|exim4-daemon-light|exim|php[0-9.]*-fpm|php[0-9.]*-cli|php-fpm|php-cli|fail2ban|mariadb-server|mysql-server|openssh-server|openssl|roundcube|roundcube-core|certbot|docker-ce|docker.io|spamassassin|rspamd|clamav-daemon|bind9|named)$'
if [ "$PKG" = apt ]; then
  up=$(apt list --upgradable 2>/dev/null | tail -n +2)
  dpkg-query -W -f='${db:Status-Abbrev}|${Package}|${Version}\n' 2>/dev/null | awk -F'|' '$1 ~ /^ii/ {print $2"|"$3}' | grep -E "$(echo "$PAT" | sed 's/\$$/\\|/; s/^\^/^/')" |
  while IFS='|' read -r pk v; do nv=$(echo "$up" | grep "^$pk/" | awk '{print $2}'); if [ -n "$nv" ]; then printf "UPD  %-24s %s  ->  %s\n" "$pk" "$v" "$nv"; else printf "OK   %-24s %s\n" "$pk" "$v"; fi; done
  hc=$(dpkg-query -W -f='${db:Status-Abbrev}|${Package}\n' 'php-horde*' 2>/dev/null | grep -c '^ii')
  if [ "${hc:-0}" -gt 0 ]; then hu=$(echo "$up" | grep -c '^php-horde'); printf "%-4s %-24s %s Pakete installiert, %s mit Update (Version php-horde: %s)\n" "$( [ "$hu" -gt 0 ] && echo UPD || echo OK)" "Horde (Debian)" "$hc" "$hu" "$(dpkg-query -W -f='${Version}' php-horde 2>/dev/null)"; fi
elif [ -n "$PKG" ]; then
  up=$($PKG -q check-update 2>/dev/null)
  rpm -qa --qf '%{NAME}|%{VERSION}-%{RELEASE}\n' 2>/dev/null | grep -E "$(echo "$PAT" | sed 's/\$$/\\|/')" | sort |
  while IFS='|' read -r pk v; do nv=$(echo "$up" | awk -v p="$pk" '$1 ~ "^"p"\\." {print $2}'); if [ -n "$nv" ]; then printf "UPD  %-24s %s  ->  %s\n" "$pk" "$v" "$nv"; else printf "OK   %-24s %s\n" "$pk" "$v"; fi; done
fi
if [ -d /usr/local/ispconfig ]; then
  iv=$( { grep -hs ISPC_APP_VERSION /usr/local/ispconfig/server/lib/config.inc.php || $SUDO grep -hs ISPC_APP_VERSION /usr/local/ispconfig/server/lib/config.inc.php; } 2>/dev/null | sed -n "s/.*'ISPC_APP_VERSION', *'\([^']*\)'.*/\1/p" | head -n 1)
  il=$(curl -s -m 10 https://www.ispconfig.org/downloads/ispconfig3_version.txt | tr -d ' \r\n')
  if [ -z "$iv" ]; then echo "??   ISPConfig                installierte Version nur mit sudo lesbar – neueste: ${il:-?}"
  elif [ "$iv" = "$il" ]; then printf "OK   %-24s %s\n" "ISPConfig" "$iv"
  else printf "UPD  %-24s %s  ->  %s   (Update: sudo ispconfig_update.sh)\n" "ISPConfig" "$iv" "${il:-?}"; fi
fi
php_eol=$(dpkg-query -W -f='${db:Status-Abbrev}|${Package}\n' 'php*-fpm' 2>/dev/null | awk -F'|' '$1 ~ /^ii/ {print $2}' | grep -oE 'php(5\.[0-9]|7\.[0-9]|8\.[01])-fpm' | tr '\n' ' ')
[ -n "$php_eol" ] && echo "!!   Veraltete PHP-Versionen ohne Sicherheitsupdates installiert: $php_eol"
if has horde && command -v pear >/dev/null 2>&1; then
  hv=$(pear list -c horde 2>/dev/null | awk 'tolower($1)=="horde"{print $2}')
  if [ -n "$hv" ]; then
    hu=$(timeout 60 pear list-upgrades -c horde 2>/dev/null | grep -cE '^horde ')
    echo "     Horde (PEAR) Version $hv – $( [ "${hu:-0}" -gt 0 ] && echo "$hu PEAR-Pakete mit Update" || echo 'keine PEAR-Updates gefunden')"
  fi
fi
echo
echo "Betriebssystem: $(pkgupd | wc -l) Paket(e) aktualisierbar.$(reboot_needed && echo '  !! Neustart erforderlich')"
exit 0
'@

$RemoteScripts.Certs = @'
echo "== Zertifikate (Abfrage auf Port 443 je Hostname) =="
printf "%6s  %-42s %s\n" "Tage" "Name" "Status"
certscan | sort -t'|' -k1,1n | while IFS='|' read -r d h st e; do
  f=""; if [ "$d" != "?" ] && [ "$d" -lt 14 ]; then f="   <-- !! bald ablaufend"; fi
  [ "$st" != ok ] && f="   <-- $st"
  printf "%6s  %-42s %s%s\n" "$d" "$h" "${e:+bis $e}" "$f"
done
echo; echo "== Mail-Ports =="
for p in 993 995 465 587 25; do
  ss -tlnH "sport = :$p" 2>/dev/null | grep -q . || continue
  case $p in 587|25) o="-starttls smtp";; *) o="";; esac
  e=$(echo | timeout 6 openssl s_client -connect 127.0.0.1:$p $o 2>/dev/null | openssl x509 -noout -enddate -subject 2>/dev/null | tr '\n' ' ')
  [ -n "$e" ] && echo "Port $p: $e" || echo "Port $p: kein TLS-Zertifikat abrufbar"
done
if [ -n "$NPM" ]; then
  echo; echo "== Erneuerungsfehler Nginx Proxy Manager (72h) =="
  docker logs "$NPM" --since 72h 2>&1 | grep -iE 'Failed to renew|rateLimited' | cut -c1-220 | tail -n 5
  echo "(leer = keine Fehler)"
fi
if has certbot && $SUDO true 2>/dev/null; then
  echo; echo "== certbot (Server) =="
  $SUDO certbot certificates 2>/dev/null | grep -E 'Certificate Name|Domains|Expiry'
fi
exit 0
'@

$RemoteScripts.MailQueue = @'
echo "== Mail-Warteschlange =="
if has mailcow; then docker exec "$(mc postfix)" postqueue -p | tail -n 40
elif command -v postqueue >/dev/null 2>&1; then
  o=$(postqueue -p 2>&1)
  if echo "$o" | grep -q 'not allowed'; then o=$($SUDO postqueue -p 2>&1) || o="!! Postfix erlaubt diesem Benutzer keinen Blick in die Warteschlange und sudo braucht ein Passwort. Im SSH-Terminal: sudo postqueue -p"; fi
  echo "$o" | tail -n 40
elif command -v exim >/dev/null 2>&1 || command -v exim4 >/dev/null 2>&1; then $SUDO exim -bp 2>&1 | tail -n 40
else echo "Kein Mailserver (Postfix/Exim) gefunden."; fi
exit 0
'@

$RemoteScripts.MailLog = @'
maillog(){
  if has mailcow; then docker logs --since 2h "$(mc postfix)" 2>&1; return; fi
  j=$(journalctl --since -2h -q --no-pager 2>/dev/null | grep ' postfix/')
  if [ -n "$j" ]; then echo "$j"
  elif [ -r /var/log/mail.log ]; then tail -n 20000 /var/log/mail.log
  elif [ -r /var/log/maillog ]; then tail -n 20000 /var/log/maillog
  else $SUDO tail -n 20000 /var/log/mail.log 2>/dev/null || $SUDO tail -n 20000 /var/log/maillog 2>/dev/null; fi
}
L=$(maillog)
echo "== Zustellungen (letzte Eintraege) =="
echo "$L" | grep -E 'status=(sent|bounced|deferred)' |
  sed -E 's/^([A-Za-z]+ +[0-9]+ [0-9:]+|[0-9T:.+-]+).* to=<([^>]+)>.*relay=([^,]+).*status=([a-z]+).*/\1  \4  \2  via \3/' | tail -n 40
echo; echo "== Abgewiesen / Login-Fehler =="
echo "$L" | grep -E 'NOQUEUE: reject|warning: .*SASL' | sed -E 's/^([A-Za-z]+ +[0-9]+ [0-9:]+) [^ ]+ postfix\/[^ ]+ /\1 /' | cut -c1-200 | tail -n 15
echo "(SASL-Fehlversuche von fremden IPs sind meist Angriffsversuche)"
exit 0
'@

$RemoteScripts.MailFlush = @'
if has mailcow; then P="docker exec $(mc postfix)"; else P=""; postqueue -p >/dev/null 2>&1 || P="$SUDO"; fi
$P postqueue -f && echo "Warteschlange wird erneut zugestellt." || echo "!! Keine Berechtigung (sudo mit Passwort noetig) – im SSH-Terminal: sudo postqueue -f"
sleep 5
$P postqueue -p | tail -n 20
exit 0
'@

$RemoteScripts.DnsCheck = @'
d="__D__"; ip="$SERVER_IP"
row(){ printf "%-4s %-20s %s\n" "$1" "$2" "$3"; }
ok(){ [ -n "$1" ] && echo "OK" || echo "!!"; }
mx=$(dig +short MX $d @1.1.1.1 | sort -n | tr '\n' ' ')
mxh=$(dig +short MX $d @1.1.1.1 | sort -n | head -n 1 | awk '{print $2}')
mxip=$(dig +short A "$mxh" @1.1.1.1 | tail -n 1)
row "$( [ -n "$ip" ] && [ "$mxip" = "$ip" ] && echo OK || echo '!!' )" "MX" "${mx:-fehlt} -> ${mxip:-?}  (dieser Server: ${ip:-?})"
spf=$(dig +short TXT $d @1.1.1.1 | grep -i 'v=spf1'); row "$(ok "$spf")" "SPF" "${spf:-fehlt}"
if has mailcow; then
  dk=$(dig +short TXT dkim._domainkey.$d @1.1.1.1 | tr -d '" \n')
  key=$(mcredis HGET DKIM_PUB_KEYS $d | tr -d ' \n')
  if [ -z "$dk" ]; then row "!!" "DKIM" "fehlt im DNS (Selector dkim)"
  elif [ -z "$key" ]; then row "!!" "DKIM" "im DNS, aber kein Schluessel in Mailcow"
  elif [ "${dk##*p=}" = "$key" ]; then row "OK" "DKIM" "stimmt mit Mailcow ueberein"
  else row "!!" "DKIM" "DNS und Mailcow-Schluessel unterschiedlich"; fi
else
  found=""
  for s in dkim default mail s1 s2 selector1 selector2 key1 k1 x google; do
    v=$(dig +short TXT $s._domainkey.$d @1.1.1.1); [ -n "$v" ] && found="$found $s"
  done
  if [ -n "$found" ]; then row "OK" "DKIM" "Selector gefunden:$found"; else row "!!" "DKIM" "kein DKIM unter gaengigen Selektoren gefunden"; fi
fi
dm=$(dig +short TXT _dmarc.$d @1.1.1.1); row "$(ok "$dm")" "DMARC" "${dm:-fehlt}"
for s in _autodiscover._tcp _imaps._tcp _submissions._tcp _submission._tcp; do
  v=$(dig +short SRV $s.$d @1.1.1.1 | tr '\n' ' '); row "$( [ -n "$v" ] && echo OK || echo '--' )" "$s" "${v:-fehlt (optional)}"
done
ac=$(dig +short autoconfig.$d @1.1.1.1 | tail -n 1); row "$( [ -n "$ip" ] && [ "$ac" = "$ip" ] && echo OK || echo '--' )" "autoconfig" "${ac:-fehlt}"
if [ -n "$ip" ]; then ptr=$(dig +short -x $ip @1.1.1.1); row "$(ok "$ptr")" "PTR $ip" "${ptr:-fehlt}"; fi
if has mailcow; then
  dom=$(docker exec "$(mc mysql)" sh -c "mysql -N -u\"\$MYSQL_USER\" -p\"\$MYSQL_PASSWORD\" \"\$MYSQL_DATABASE\" -e \"SELECT CONCAT(active,' ',(SELECT COUNT(*) FROM mailbox WHERE domain='$d')) FROM domain WHERE domain='$d' UNION SELECT CONCAT('alias->',target_domain,' 0') FROM alias_domain WHERE alias_domain='$d'\" 2>/dev/null")
  if [ -z "$dom" ]; then row "!!" "Mailcow" "Domain nicht angelegt"; else row "OK" "Mailcow" "angelegt (aktiv/Postfaecher: $dom)"; fi
fi
exit 0
'@

$RemoteScripts.ContainerList = @'
docker ps -a --format '{{.Names}}|{{.State}}|{{.Label "com.docker.compose.project.working_dir"}}' | sort
'@

$RemoteScripts.ContainerStats = @'
echo "== Ressourcen pro Container =="
docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.NetIO}}' | sort -k2 -rn
'@

$RemoteScripts.ContainerLogs   = 'echo "== Logs __C__ (letzte 200 Zeilen) =="; docker logs --tail 200 --timestamps __C__ 2>&1 | cut -c1-300'
$RemoteScripts.ContainerInfo   = @'
docker inspect __C__ --format 'Name: {{.Name}}
Image: {{.Config.Image}}
Status: {{.State.Status}} seit {{.State.StartedAt}} (Neustarts: {{.RestartCount}})
Health: {{with index .State "Health"}}{{.Status}}{{else}}-{{end}}
Compose: {{index .Config.Labels "com.docker.compose.project.working_dir"}}
Netze: {{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}
Ports: {{range $p,$b := .NetworkSettings.Ports}}{{$p}}{{if $b}}->{{range $b}}{{.HostIp}}:{{.HostPort}} {{end}}{{end}}  {{end}}'
'@
$RemoteScripts.ContainerRestart = 'docker restart __C__ && echo "__C__ neu gestartet." && sleep 3 && docker ps -a --filter name=^__C__$ --format "{{.Names}}  {{.Status}}"'
$RemoteScripts.ContainerStop    = 'docker stop __C__ && echo "__C__ gestoppt."'
$RemoteScripts.ContainerStart   = 'docker start __C__ && echo "__C__ gestartet." && sleep 3 && docker ps -a --filter name=^__C__$ --format "{{.Names}}  {{.Status}}"'
$RemoteScripts.ProjectUpdate    = @'
cd "__DIR__" || exit 1
echo "== Aktualisiere Projekt __DIR__ =="
ts=$(date +%Y%m%d-%H%M%S)
for f in docker-compose.yml compose.yml; do [ -f $f ] && cp $f $f.bak-$ts; done
docker compose pull 2>&1 | grep -vE 'Pulling fs layer|Waiting|Downloading|Extracting|Verifying'
docker compose up -d 2>&1
# Sicherheitsnetz: Container, die trotz neuem Image noch das alte benutzen, gezielt neu erstellen
for svc in $(docker compose config --services); do
  cid=$(docker compose ps -q "$svc" | head -n 1); [ -z "$cid" ] && continue
  img=$(docker inspect -f '{{.Config.Image}}' "$cid")
  run=$(docker inspect -f '{{.Image}}' "$cid"); want=$(docker image inspect -f '{{.Id}}' "$img" 2>/dev/null)
  if [ -n "$want" ] && [ "$run" != "$want" ]; then
    echo "-> $svc laeuft noch mit altem Image, wird neu erstellt"
    docker compose up -d --force-recreate --no-deps "$svc" 2>&1 | tail -n 2
  fi
done
echo; docker compose ps --format 'table {{.Name}}\t{{.Image}}\t{{.Status}}'
echo; docker image prune -f | tail -n 1
'@

$RemoteScripts.NewService = @'
name="__N__"; dir="$STACK_ROOT/$name"
if [ -e "$dir" ]; then echo "!! $dir existiert bereits – abgebrochen."; exit 1; fi
if docker ps -a --format '{{.Names}}' | grep -qx "$name"; then echo "!! Container $name existiert bereits – abgebrochen."; exit 1; fi
mkdir -p "$dir" 2>/dev/null || $SUDO mkdir -p "$dir"
[ -w "$dir" ] || $SUDO chown "$(id -un)" "$dir"
cd "$dir" || { echo "!! Ordner $dir konnte nicht angelegt werden."; exit 1; }
for d in __DIRS__; do mkdir -p "data/$d"; done
echo "__B64__" | base64 -d > docker-compose.yml
echo "== $dir/docker-compose.yml =="; cat docker-compose.yml; echo
docker compose config -q || { echo "!! compose-Datei ungueltig – abgebrochen."; exit 1; }
docker compose pull 2>&1 | grep -vE 'Pulling fs layer|Waiting|Downloading|Extracting|Verifying'
docker compose up -d 2>&1 || { echo "!! Start fehlgeschlagen. Ordner $dir bleibt zur Fehlersuche bestehen."; exit 1; }
sleep 5
echo; docker compose ps --format 'table {{.Name}}\t{{.Status}}'
echo; echo "== Erste Log-Zeilen =="; docker logs --tail 20 "$name" 2>&1
'@

$RemoteScripts.InstalledApps = @'
docker ps -a --format 'IMG|{{.Image}}' | sed -E 's/:[^/:]*$//' | sort -u
ls -1 "$STACK_ROOT" 2>/dev/null | sed 's/^/DIR|/'
exit 0
'@

$RemoteScripts.NewStack = @'
name="__N__"; dir="$STACK_ROOT/$name"
if [ -e "$dir" ]; then echo "!! $dir existiert bereits – abgebrochen."; exit 1; fi
mkdir -p "$dir" 2>/dev/null || $SUDO mkdir -p "$dir"
[ -w "$dir" ] || $SUDO chown "$(id -un)" "$dir"
cd "$dir" || { echo "!! Ordner $dir konnte nicht angelegt werden."; exit 1; }
echo "__B64C__" | base64 -d > docker-compose.yml
echo "__B64E__" | base64 -d > .env; chmod 600 .env
tmp=$(mktemp -d)
if ! docker compose config --format json > "$tmp/c.json" 2> "$tmp/c.err"; then echo "!! compose-Datei ungueltig:"; head -c 1200 "$tmp/c.err"; echo; echo "Ordner $dir bleibt zur Fehlersuche bestehen."; exit 1; fi
# Override: keine Ports nach aussen, Web-Dienste ins NPM-Netz
python3 - "$NPM_NET" "$tmp/c.json" > docker-compose.override.yml 2> "$tmp/web.txt" <<'PY'
import json, sys
net, f = sys.argv[1], sys.argv[2]
cfg = json.load(open(f))
out = []
for name, s in (cfg.get("services") or {}).items():
    ports = s.get("ports") or []
    if not ports or s.get("network_mode"):
        continue
    nets = list((s.get("networks") or {"default": None}).keys())
    out.append(f"  {name}:")
    out.append("    ports: !reset []")
    out.append("    networks:")
    for n in dict.fromkeys(nets + [net]):
        out.append(f"      {n}: {{}}")
    sys.stderr.write("WEB %s %s\n" % (name, " ".join(sorted({str(p.get('target')) + ('/udp' if p.get('protocol') == 'udp' else '') for p in ports}))))
if out:
    print("services:"); print("\n".join(out))
    print("networks:"); print(f"  {net}:"); print("    external: true")
else:
    print("services: {}")
PY
echo "== $dir/docker-compose.yml =="; cat docker-compose.yml; echo
echo "== docker-compose.override.yml (von ServerAdmin erzeugt) =="; cat docker-compose.override.yml; echo
docker compose config -q || { echo "!! compose mit Override ungueltig – abgebrochen."; exit 1; }
docker compose pull 2>&1 | grep -vE 'Pulling fs layer|Waiting|Downloading|Extracting|Verifying'
docker compose up -d 2>&1 || { echo "!! Start fehlgeschlagen. Ordner $dir bleibt zur Fehlersuche bestehen."; exit 1; }
sleep 8
echo; docker compose ps --format 'table {{.Name}}\t{{.Service}}\t{{.Status}}'
echo; echo "== Ziele fuer den Nginx Proxy Manager =="
while read -r tag svc ports; do
  [ "$tag" = WEB ] || continue
  cn=$(docker compose ps --format '{{.Name}}|{{.Service}}' | awk -F'|' -v s="$svc" '$2==s{print $1; exit}')
  echo "Forward Hostname: ${cn:-$svc}    Port(s) im Container: $ports"
done < "$tmp/web.txt"
rm -rf "$tmp"
'@

$RemoteScripts.Ports = @'
echo "== Von aussen erreichbare Ports (alle Interfaces) =="
ss -tulnH | awk '$5 !~ /^(127\.|\[::1\]|127\.0\.0\.53)/ {print $1, $5}' | sort -u
if has docker; then
  echo; echo "== Von Docker veroeffentlicht (umgeht ufw!) =="
  docker ps --format '{{.Names}}: {{.Ports}}' | grep -E '0\.0\.0\.0|\[::\]' | sed -E 's/, \[::\][^,]*//g; s/, [0-9]+\/tcp//g'
fi
exit 0
'@

# --- Angriffs-Analyse + Auto-Sperre (Quelltexte liegen als Dateien neben dem Tool) ---
function Get-ToolFile([string]$Name) { (Get-Content (Join-Path $ToolDir $Name) -Raw).Replace("`r`n", "`n") }
function ConvertTo-B64([string]$s) { [Convert]::ToBase64String([System.Text.UTF8Encoding]::new($false).GetBytes($s)) }
$CollectB64 = ConvertTo-B64 (Get-ToolFile 'collect.sh')
$AttacksB64 = ConvertTo-B64 (Get-ToolFile 'attacks.py')
$AutobanB64 = ConvertTo-B64 (Get-ToolFile 'autoban.sh')
$TrafficB64 = ConvertTo-B64 (Get-ToolFile 'traffic.py')

$RemoteScripts.AttackScan = @'
JR=journalctl
if [ "$(id -u)" != 0 ] && ! id -nG | grep -qwE 'adm|systemd-journal'; then JR="$SUDO journalctl"; fi
w=$(mktemp -d)
echo '__COLLECTB64__' | base64 -d > "$w/collect.sh"
echo '__PYB64__' | base64 -d > "$w/attacks.py"
. "$w/collect.sh"
f2bwl=/etc/fail2ban/jail.d/zz-serveradmin-whitelist.local
WL="$( [ -f $f2bwl ] && sed -n 's/^ignoreip *= *//p' $f2bwl )"
has mailcow && WL="$WL $(mcredis HKEYS F2B_WHITELIST)"
PROTECT="$SERVER_IP $(hostname -I 2>/dev/null) ${SSH_CLIENT%% *}"
sa_collect __H__ "__SRC__" | SA_WL="$WL" SA_PROTECT="$PROTECT" python3 "$w/attacks.py" ui __H__ "__SRCC__"
rm -rf "$w"
exit 0
'@.Replace('__COLLECTB64__', $CollectB64).Replace('__PYB64__', $AttacksB64)

$RemoteScripts.AutobanStatus = @'
[ -x /usr/local/sbin/serveradmin-autoban ] && echo "INST|1" || echo "INST|0"
[ -f /etc/serveradmin/autoban.conf ] && grep -E '^[A-Z0-9_]+=' /etc/serveradmin/autoban.conf | sed 's/^/CONF|/'
echo "TIMER|$(systemctl is-active serveradmin-autoban.timer 2>/dev/null)"
echo "NEXT|$(systemctl list-timers serveradmin-autoban.timer --all --no-legend 2>/dev/null | awk 'NF>=6 {print $3" "$4" (in "$5")"; exit}')"
n=$(grep -c ' gesperrt ' /var/log/serveradmin-autoban.log 2>/dev/null); echo "COUNT|${n:-0}"
echo "LASTBAN|$(grep ' gesperrt ' /var/log/serveradmin-autoban.log 2>/dev/null | tail -n 1)"
exit 0
'@

$RemoteScripts.AutobanSave = @'
printf '%s\n' "# ServerAdmin Auto-Sperre - bitte ueber das Tool aendern" "ENABLED=__E__" "WINDOW_HOURS=__W__" "THRESH_SSH=__TSSH__" "THRESH_SMTP=__TSMTP__" "THRESH_IMAP=__TIMAP__" "THRESH_WEB=__TWEB__" "NET24_IPS=__N__" "NET24_SUM=__M__" "THRESHOLD=__TMIN__" 'SOURCES="__SRC__"' |
  $SUDO tee /etc/serveradmin/autoban.conf >/dev/null && echo "OK  Einstellungen gespeichert" || echo "!!  Speichern fehlgeschlagen (Einrichtung ausgefuehrt? sudo?)"
cat /etc/serveradmin/autoban.conf 2>/dev/null
exit 0
'@

$RemoteScripts.AutobanRun = @'
echo "== Auto-Sperre wird jetzt ausgefuehrt =="
cnt(){ local n; n=$(grep -c ' gesperrt ' /var/log/serveradmin-autoban.log 2>/dev/null); echo "${n:-0}"; }
before=$(cnt)
$SUDO systemctl start serveradmin-autoban.service && echo "OK  Durchlauf beendet" || echo "!!  Start fehlgeschlagen"
after=$(cnt); neu=$((after - before))
echo "Neu gesperrt: $neu"
[ "$neu" -gt 0 ] && grep ' gesperrt ' /var/log/serveradmin-autoban.log | tail -n "$neu"
grep 'FEHLER' /var/log/serveradmin-autoban.log 2>/dev/null | tail -n 3
exit 0
'@

$RemoteScripts.AutobanLog = @'
echo "== Protokoll der Auto-Sperre (letzte 150 Eintraege) =="
tail -n 150 /var/log/serveradmin-autoban.log 2>/dev/null || echo "(noch keine Eintraege)"
exit 0
'@

# --- Traffic (historische Aufzeichnung der Verursacher) ---
$RemoteScripts.TrafficStatus = @'
command -v vnstat >/dev/null 2>&1 && echo "VNSTAT|1" || echo "VNSTAT|0"
[ -f /usr/local/lib/serveradmin/traffic.py ] && echo "INST|1" || echo "INST|0"
echo "TIMER|$(systemctl is-active serveradmin-traffic.timer 2>/dev/null)"
echo "NEXT|$(systemctl list-timers serveradmin-traffic.timer --all --no-legend 2>/dev/null | awk 'NF>=4{print $1" "$2" "$3" "$4; exit}')"
IF=$(sed -n 's/^IFACE=//p' /etc/serveradmin/traffic.conf 2>/dev/null); [ -z "$IF" ] && IF=$(ip route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p')
echo "IFACE|$IF"
echo "ACCT|$(cat /proc/sys/net/netfilter/nf_conntrack_acct 2>/dev/null)"
echo "DBSIZE|$(stat -c %s /var/lib/serveradmin/traffic.db 2>/dev/null || echo 0)"
exit 0
'@

$RemoteScripts.TrafficReport = @'
echo "===REPORT==="
if [ -f /usr/local/lib/serveradmin/traffic.py ]; then python3 /usr/local/lib/serveradmin/traffic.py report __H__ 2>/dev/null; else echo "M|0|0|0"; fi
echo "===VNSTAT==="
IF=$(sed -n 's/^IFACE=//p' /etc/serveradmin/traffic.conf 2>/dev/null); [ -z "$IF" ] && IF=$(ip route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p')
if command -v vnstat >/dev/null 2>&1; then vnstat -i "$IF" --json 2>/dev/null || vnstat --json 2>/dev/null || echo '{}'; else echo '{}'; fi
exit 0
'@

$RemoteScripts.TrafficGraph = @'
IF=$(sed -n 's/^IFACE=//p' /etc/serveradmin/traffic.conf 2>/dev/null); [ -z "$IF" ] && IF=$(ip route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p')
if ! command -v vnstat >/dev/null 2>&1; then echo "vnstat ist nicht installiert - bitte 'Einrichtung / Update' ausfuehren."; exit 0; fi
echo "== Interface: $IF =="
echo; echo "== Pro Stunde =="; vnstat -i "$IF" -h 2>/dev/null
echo; echo "== Pro Tag =="; vnstat -i "$IF" -d 2>/dev/null
echo; echo "== Pro Monat =="; vnstat -i "$IF" -m 2>/dev/null
echo; echo "== Top-Tage =="; vnstat -i "$IF" -t 2>/dev/null
exit 0
'@

$RemoteScripts.TrafficSample = @'
echo "== Messung wird ausgeloest =="
$SUDO systemctl start serveradmin-traffic.service 2>&1 && echo "OK  Messung durchgefuehrt (im Fenster 'Aktualisieren' klicken)" || echo "!!  Start fehlgeschlagen (Einrichtung ausgefuehrt?)"
exit 0
'@

$RemoteScripts.Logins = @'
echo "== Letzte Anmeldungen =="
last -n 15 -a 2>/dev/null | head -n 15
echo; echo "== SSH letzte 24h (Zusammenfassung) =="
L=$(journalctl -u ssh -u sshd --since -24h -q --no-pager 2>/dev/null)
[ -z "$L" ] && L=$(tail -n 20000 /var/log/auth.log 2>/dev/null || tail -n 20000 /var/log/secure 2>/dev/null || $SUDO tail -n 20000 /var/log/auth.log 2>/dev/null || $SUDO tail -n 20000 /var/log/secure 2>/dev/null)
echo "$L" | grep -oE 'Accepted [a-z]+ for [^ ]+ from [^ ]+|Invalid user [^ ]+ from [^ ]+|Failed [a-z]+ for [^ ]+ from [^ ]+' | sed -E 's/ port.*//' | sort | uniq -c | sort -rn | head -n 20
exit 0
'@

$RemoteScripts.BanList = @'
F2B="$SUDO fail2ban-client"
if has fail2ban && $F2B status >/dev/null 2>&1; then
  echo "INFO|sudo-ok"
  for j in $($F2B status | sed -n 's/.*Jail list:[[:space:]]*//p' | tr ',' ' '); do
    echo "JAIL|$j"
    $F2B get "$j" banip --with-time 2>/dev/null | while read -r ip d1 t1 plus secs eq d2 t2; do
      [ -n "$ip" ] && echo "BAN|fail2ban|$j|$ip|$(date -d "$d2 $t2" +%s 2>/dev/null)"
    done
    $F2B get "$j" ignoreip 2>/dev/null | sed -n 's/^[|`]- *//p' | while read -r e; do [ -n "$e" ] && echo "WLJ|$j|$e"; done
  done
elif has fail2ban; then
  echo "INFO|nosudo"
else
  echo "INFO|nof2b"
fi
f=/etc/fail2ban/jail.d/zz-serveradmin-whitelist.local
[ -f $f ] && sed -n 's/^ignoreip *= *//p' $f | tr ' ' '\n' | grep -vE '^(127\.0\.0\.1/8|::1)?$' | sed 's/^/WLFILE|/'
if has mailcow; then
  mcredis HGETALL F2B_ACTIVE_BANS | paste - - | while read -r net exp; do [ -n "$net" ] && echo "BAN|mailcow|netfilter|$net|$exp"; done
  mcredis HKEYS F2B_BLACKLIST | while read -r net; do [ -n "$net" ] && echo "BAN|mailcow|denylist|$net|perm"; done
  mcredis HKEYS F2B_WHITELIST | while read -r net; do [ -n "$net" ] && echo "WL|mailcow|$net"; done
fi
if [ -f /etc/serveradmin/blocklist.txt ] && systemctl is-enabled serveradmin-blocklist >/dev/null 2>&1; then
  echo "INFO|perm-ok"
  grep -vE '^[[:space:]]*(#|$)' /etc/serveradmin/blocklist.txt | while read -r n; do echo "BAN|perm|blocklist|$n|perm"; done
fi
exit 0
'@

$RemoteScripts.BanAction = @'
valid(){ python3 -c 'import ipaddress,sys; ipaddress.ip_network(sys.argv[1], strict=False)' "$1" 2>/dev/null; }
R(){ has mailcow && mcredis "$@" >/dev/null; }
F2B="$SUDO fail2ban-client"
f=/etc/fail2ban/jail.d/zz-serveradmin-whitelist.local
cur=$( [ -f $f ] && sed -n 's/^ignoreip *= *//p' $f | tr ' ' '\n' | grep -vE '^(127\.0\.0\.1/8|::1)?$' )
wlchanged=0
PL=/etc/serveradmin/blocklist.txt; PN=/etc/serveradmin/blocklist.nft
perm=$( [ -f $PL ] && grep -vE '^[[:space:]]*(#|$)' $PL )
permchanged=0
# Schutzliste: diese Netze duerfen nie permanent gesperrt werden
mcwl=$(has mailcow && mcredis HKEYS F2B_WHITELIST)
PROTECT="${SSH_CLIENT%% *} $SERVER_IP 127.0.0.0/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 ::1/128 fc00::/7 fe80::/10 $(hostname -I 2>/dev/null) $(echo $cur) $(echo $mcwl)"
permcheck(){ python3 - "$1" $PROTECT <<'PY'
import ipaddress, sys
try:
    n = ipaddress.ip_network(sys.argv[1], strict=False)
except ValueError:
    print("ungueltig"); sys.exit(1)
if (n.version == 4 and n.prefixlen < 8) or (n.version == 6 and n.prefixlen < 16):
    print("Bereich zu gross (mindestens /8 bzw. /16)"); sys.exit(1)
for w in sys.argv[2:]:
    try:
        m = ipaddress.ip_network(w, strict=False)
    except ValueError:
        continue
    if n.version == m.version and n.overlaps(m):
        print("ueberschneidet geschuetzte/whitelisted Adresse " + w); sys.exit(1)
print(n.network_address if n.prefixlen == n.max_prefixlen else n)
PY
}
while IFS='|' read -r op src jail ip; do
  [ -z "$op" ] && continue
  if ! valid "$ip"; then echo "!!  ungueltige IP/Netz: $ip"; continue; fi
  case "$op|$src" in
    unban\|fail2ban)
      if [[ "$jail" =~ ^[A-Za-z0-9_.-]+$ ]] && $F2B set "$jail" unbanip "$ip" >/dev/null 2>&1; then echo "OK  $ip in fail2ban/$jail freigegeben"; else echo "!!  $ip in fail2ban/$jail: Freigabe fehlgeschlagen"; fi ;;
    unban\|mailcow)
      if [ "$jail" = denylist ]; then R HDEL F2B_BLACKLIST "$ip"; echo "OK  $ip aus Mailcow-Denylist entfernt"
      else R HSET F2B_QUEUE_UNBAN "$ip" 1; echo "OK  $ip bei Mailcow freigegeben (wird in wenigen Sekunden aktiv)"; fi ;;
    wladd\|fail2ban) cur=$(printf '%s\n%s\n' "$cur" "$ip" | grep -v '^$' | sort -u); wlchanged=1 ;;
    wldel\|fail2ban) cur=$(printf '%s\n' "$cur" | grep -vxF "$ip"); wlchanged=1 ;;
    wladd\|mailcow) R HSET F2B_WHITELIST "$ip" 1; echo "OK  $ip zur Mailcow-Whitelist hinzugefuegt" ;;
    wldel\|mailcow) R HDEL F2B_WHITELIST "$ip"; echo "OK  $ip aus Mailcow-Whitelist entfernt" ;;
    permadd\|perm)
      if n=$(permcheck "$ip"); then perm=$(printf '%s\n%s\n' "$perm" "$n" | grep -v '^$' | sort -u); permchanged=1; echo "OK  $n wird permanent gesperrt"
      else echo "!!  $ip NICHT gesperrt: $n"; fi ;;
    permdel\|perm) perm=$(printf '%s\n' "$perm" | grep -vxF "$ip"); permchanged=1; echo "OK  $ip aus der permanenten Sperrliste entfernt" ;;
  esac
done <<< "$(echo '__B64__' | base64 -d)"
if [ $permchanged = 1 ]; then
  if [ ! -f $PL ]; then
    echo "!!  Permanente Sperrliste ist nicht eingerichtet - bitte 'Einrichtung' ausfuehren."
  else
    v4=$(printf '%s\n' "$perm" | grep -v ':' | grep -v '^$' | paste -sd, -)
    v6=$(printf '%s\n' "$perm" | grep ':' | paste -sd, -)
    e4=""; [ -n "$v4" ] && e4=" elements = { $v4 };"
    e6=""; [ -n "$v6" ] && e6=" elements = { $v6 };"
    old=$(cat $PN 2>/dev/null)
    {
      echo "# Verwaltet von ServerAdmin ($(date '+%Y-%m-%d %H:%M')) - bitte ueber das Tool aendern"
      echo "table inet serveradmin"
      echo "delete table inet serveradmin"
      echo "table inet serveradmin {"
      echo "  set block4 { type ipv4_addr; flags interval; auto-merge;$e4 }"
      echo "  set block6 { type ipv6_addr; flags interval; auto-merge;$e6 }"
      echo "  chain pre { type filter hook prerouting priority -300; policy accept; ip saddr @block4 counter drop; ip6 saddr @block6 counter drop; }"
      echo "}"
    } | $SUDO tee $PN >/dev/null
    if $SUDO nft -f $PN 2>/tmp/serveradmin-nft.err; then
      { echo "# Permanente Sperrliste (ServerAdmin) - bitte ueber das Tool aendern"; printf '%s\n' "$perm" | grep -v '^$'; } | $SUDO tee $PL >/dev/null
      echo "OK  Sperrliste aktiv: $(printf '%s\n' "$perm" | grep -vc '^$') Eintrag/Eintraege (gilt fuer alle Dienste)"
    else
      echo "!!  Firewall-Regel konnte nicht geladen werden: $(head -c 300 /tmp/serveradmin-nft.err)"
      printf '%s\n' "$old" | $SUDO tee $PN >/dev/null && $SUDO nft -f $PN && echo "    alter Stand wiederhergestellt"
    fi
  fi
fi
if [ $wlchanged = 1 ]; then
  list=$(echo $cur)
  if { echo "# Verwaltet von ServerAdmin ($(date '+%Y-%m-%d %H:%M')) - bitte ueber das Tool aendern"; echo "[DEFAULT]"; echo "ignoreip = 127.0.0.1/8 ::1 $list"; } | $SUDO tee $f >/dev/null && $F2B reload >/dev/null 2>&1; then
    echo "OK  fail2ban-Whitelist gespeichert und neu geladen: ${list:-(leer)}"
  else
    echo "!!  fail2ban-Whitelist konnte nicht gespeichert werden - Einrichtung ausgefuehrt?"
  fi
fi
exit 0
'@

# Einrichtungsskript (laeuft einmal als root): permanente Sperrliste + Systemd-Dienst + enge sudo-Regel
$SetupScript = @'
set -e
NFT=$(command -v nft || echo /usr/sbin/nft)
if [ ! -x "$NFT" ]; then echo "!! nftables (nft) ist nicht installiert - permanente Sperrliste nicht moeglich."; exit 1; fi
mkdir -p /etc/serveradmin
[ -f /etc/serveradmin/blocklist.txt ] || echo "# Permanente Sperrliste (ServerAdmin) - bitte ueber das Tool aendern" > /etc/serveradmin/blocklist.txt
if [ ! -f /etc/serveradmin/blocklist.nft ]; then
cat > /etc/serveradmin/blocklist.nft <<'EOF'
# Verwaltet von ServerAdmin - bitte ueber das Tool aendern
table inet serveradmin
delete table inet serveradmin
table inet serveradmin {
  set block4 { type ipv4_addr; flags interval; auto-merge; }
  set block6 { type ipv6_addr; flags interval; auto-merge; }
  chain pre { type filter hook prerouting priority -300; policy accept; ip saddr @block4 counter drop; ip6 saddr @block6 counter drop; }
}
EOF
fi
chmod 644 /etc/serveradmin/blocklist.txt /etc/serveradmin/blocklist.nft
cat > /etc/systemd/system/serveradmin-blocklist.service <<EOF
[Unit]
Description=ServerAdmin: permanente IP-Sperrliste (nftables)
Wants=network-pre.target
Before=network-pre.target
DefaultDependencies=no
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$NFT -f /etc/serveradmin/blocklist.nft
ExecStop=$NFT delete table inet serveradmin

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now serveradmin-blocklist.service
echo "Sperrliste eingerichtet (Dienst serveradmin-blocklist aktiv)"

# Auto-Sperre (Log-Auswertung per Timer, standardmaessig ausgeschaltet)
mkdir -p /usr/local/lib/serveradmin
echo '__COLLECTB64__' | base64 -d > /usr/local/lib/serveradmin/collect.sh
echo '__PYB64__' | base64 -d > /usr/local/lib/serveradmin/attacks.py
echo '__AUTOBANB64__' | base64 -d > /usr/local/sbin/serveradmin-autoban
chmod 644 /usr/local/lib/serveradmin/collect.sh /usr/local/lib/serveradmin/attacks.py
chmod 755 /usr/local/sbin/serveradmin-autoban
[ -f /etc/serveradmin/autoban.conf ] || printf '%s\n' "# ServerAdmin Auto-Sperre - bitte ueber das Tool aendern" "ENABLED=0" "WINDOW_HOURS=24" "THRESH_SSH=10" "THRESH_SMTP=20" "THRESH_IMAP=20" "THRESH_WEB=0" "NET24_IPS=0" "NET24_SUM=0" > /etc/serveradmin/autoban.conf
chmod 644 /etc/serveradmin/autoban.conf
touch /var/log/serveradmin-autoban.log; chmod 644 /var/log/serveradmin-autoban.log
cat > /etc/systemd/system/serveradmin-autoban.service <<'EOF'
[Unit]
Description=ServerAdmin: Auto-Sperre nach Login-Fehlversuchen
After=network-online.target docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/serveradmin-autoban
Nice=10
EOF
cat > /etc/systemd/system/serveradmin-autoban.timer <<'EOF'
[Unit]
Description=ServerAdmin: Auto-Sperre alle 10 Minuten

[Timer]
OnBootSec=5min
OnUnitActiveSec=10min
AccuracySec=1min

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now serveradmin-autoban.timer
echo "Auto-Sperre installiert (Timer alle 10 Minuten, Einstellungen im Tool, standardmaessig AUS)"

U="${SUDO_USER:-}"
if [ -n "$U" ] && [ "$U" != root ]; then
  F2BP=$(command -v fail2ban-client || true); TEEP=$(command -v tee); SCTL=$(command -v systemctl)
  t=$(mktemp)
  {
    echo "# ServerAdmin: fail2ban und Sperrliste ohne Passwort verwalten (nur diese Befehle)"
    printf 'Cmnd_Alias SA_ADMIN = %s%s /etc/fail2ban/jail.d/zz-serveradmin-whitelist.local, %s /etc/serveradmin/blocklist.txt, %s /etc/serveradmin/blocklist.nft, %s -f /etc/serveradmin/blocklist.nft, %s /etc/serveradmin/autoban.conf, %s start serveradmin-autoban.service\n' "${F2BP:+$F2BP, }" "$TEEP" "$TEEP" "$TEEP" "$NFT" "$TEEP" "$SCTL"
    echo "$U ALL=(root) NOPASSWD: SA_ADMIN"
  } > "$t"
  if visudo -cf "$t" >/dev/null; then
    install -m 440 -o root -g root "$t" /etc/sudoers.d/serveradmin
    echo "sudo-Regel /etc/sudoers.d/serveradmin fuer $U installiert"
  else
    echo "!! sudo-Regel ungueltig - nicht installiert:"; cat "$t"
  fi
  rm -f "$t"
fi
echo
echo "EINRICHTUNG ERFOLGREICH - im Tool auf Aktualisieren klicken"
'@

# Einrichtung der Traffic-Aufzeichnung (laeuft als root via Terminal). Platzhalter __TRAFFICB64__.
$TrafficSetupScript = @'
set -e
export DEBIAN_FRONTEND=noninteractive
IFACE=$(ip route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p'); [ -z "$IFACE" ] && IFACE=$(ls /sys/class/net | grep -vE '^(lo|docker|br-|veth)' | head -n1)
echo "Haupt-Netzwerkkarte: $IFACE"
echo "== Pakete installieren (vnstat, conntrack) =="
apt-get update
apt-get install -y vnstat conntrack
echo "== conntrack-Byte-Zaehlung einschalten =="
modprobe nf_conntrack 2>/dev/null || true
echo 'net.netfilter.nf_conntrack_acct = 1' > /etc/sysctl.d/99-serveradmin-traffic.conf
sysctl -w net.netfilter.nf_conntrack_acct=1 >/dev/null 2>&1 || true
echo "== vnstat-Dienst =="
systemctl enable --now vnstat 2>&1 | tail -n1 || true
vnstat --add -i "$IFACE" 2>/dev/null || true
systemctl restart vnstat 2>/dev/null || true
echo "== Collector installieren =="
mkdir -p /usr/local/lib/serveradmin /var/lib/serveradmin /etc/serveradmin
echo '__TRAFFICB64__' | base64 -d > /usr/local/lib/serveradmin/traffic.py
chmod 644 /usr/local/lib/serveradmin/traffic.py
printf 'IFACE=%s\n' "$IFACE" > /etc/serveradmin/traffic.conf
python3 /usr/local/lib/serveradmin/traffic.py init
python3 /usr/local/lib/serveradmin/traffic.py sample || true   # erste Basislinie
chmod 755 /var/lib/serveradmin; chmod 644 /var/lib/serveradmin/traffic.db 2>/dev/null || true
cat > /etc/systemd/system/serveradmin-traffic.service <<'EOF'
[Unit]
Description=ServerAdmin: Traffic-Verursacher messen (Container + Gegenstellen)
After=network-online.target docker.service

[Service]
Type=oneshot
ExecStart=/usr/bin/python3 /usr/local/lib/serveradmin/traffic.py sample
ExecStartPost=/bin/sh -c 'chmod 644 /var/lib/serveradmin/traffic.db 2>/dev/null || true'
Nice=15
IOSchedulingClass=idle
EOF
cat > /etc/systemd/system/serveradmin-traffic.timer <<'EOF'
[Unit]
Description=ServerAdmin: Traffic-Messung alle 10 Minuten

[Timer]
OnBootSec=3min
OnUnitActiveSec=10min
AccuracySec=1min

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now serveradmin-traffic.timer
echo "Traffic-Messung installiert (Timer alle 10 Minuten)"
# sudo-Regel: Nutzer darf die Messung manuell ausloesen
U="${SUDO_USER:-}"
if [ -n "$U" ] && [ "$U" != root ]; then
  SCTL=$(command -v systemctl); t=$(mktemp)
  printf '%s ALL=(root) NOPASSWD: %s start serveradmin-traffic.service\n' "$U" "$SCTL" > "$t"
  if visudo -cf "$t" >/dev/null; then install -m 440 -o root -g root "$t" /etc/sudoers.d/serveradmin-traffic; echo "sudo-Regel fuer manuelle Messung installiert"; fi
  rm -f "$t"
fi
echo
echo "EINRICHTUNG ERFOLGREICH - im Tool auf Aktualisieren klicken."
echo "Hinweis: Der Gesamtverlauf (vnstat) und die Verursacher sammeln sich ab jetzt alle 10 Minuten;"
echo "erste aussagekraeftige Zahlen nach etwa 10-20 Minuten."
'@

function Get-RemoteScript([string]$Name, [hashtable]$Vars = @{}) {
    $s = $RemoteScripts[$Name]
    foreach ($k in $Vars.Keys) { $s = $s.Replace("__${k}__", [string]$Vars[$k]) }
    return (Get-Prelude) + $s.Replace("`r`n", "`n")
}

# ---------------------------------------------------------------------------
# Kommandozeile (ohne Fenster)
# ---------------------------------------------------------------------------
if ($Run) {
    $list = Get-Servers
    $prof = if ($Server) { $list | Where-Object { $_.Alias -eq $Server -or $_.Name -eq $Server } | Select-Object -First 1 } else { $list[0] }
    if (-not $prof) { throw "Server '$Server' nicht in servers.json" }
    $con = Connect-Server $prof
    if (-not $con.Ok) { throw "Verbindung/Erkennung fehlgeschlagen:`n$($con.Output)" }
    if ($Run -eq 'Detect') { $script:Caps.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0,-16} {1}' -f $_.Name, $_.Value }; "SERVER_IP        $script:ServerIp"; return }
    if (-not $RemoteScripts.Contains($Run)) { throw "Unbekannte Aktion '$Run'. Verfuegbar: Detect, $($RemoteScripts.Keys -join ', ')" }
    if ($Domain -and $Domain -notmatch '^[a-z0-9.-]+$') { throw 'Ungueltige Domain' }
    $b64 = [Convert]::ToBase64String([System.Text.UTF8Encoding]::new($false).GetBytes((@($Actions) -join "`n") + "`n"))
    Invoke-RemoteSync (Get-RemoteScript $Run @{ D = $Domain; B64 = $b64 })
    return
}

# ---------------------------------------------------------------------------
# Fenster: Server-Auswahl
# ---------------------------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$UiFont = [System.Drawing.Font]::new('Segoe UI', 9.5)

# --- Bildschirmfotos fuer die Anleitung (-Screenshots <Ordner> [-Anonymize]) ---
$script:AnonMap = [ordered]@{}
if ($Anonymize -and $Screenshots) {
    $mapFile = Join-Path $ToolDir 'anonymize.json'   # optional: eigene Ersetzungen { "echt": "ersatz", ... }
    if (Test-Path $mapFile) { (Get-Content $mapFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $script:AnonMap[$_.Name] = $_.Value } }
}
function Hide-Text([string]$s) {
    if (-not $s -or -not $script:AnonMap.Count) { return $s }
    foreach ($k in $script:AnonMap.Keys) { $s = [regex]::Replace($s, "(?<![A-Za-z0-9])$([regex]::Escape($k))(?![A-Za-z0-9])", [string]$script:AnonMap[$k], 'IgnoreCase') }
    return $s
}
function Protect-Form($Root) {
    if (-not $script:AnonMap.Count) { return }
    $Root.Text = Hide-Text $Root.Text
    $stack = [System.Collections.Generic.Stack[object]]::new(); $stack.Push($Root)
    while ($stack.Count) {
        $c = $stack.Pop()
        foreach ($ch in $c.Controls) { $stack.Push($ch) }
        if ($c -is [System.Windows.Forms.DataGridView]) { foreach ($row in $c.Rows) { foreach ($cell in $row.Cells) { if ($cell.Value -is [string]) { $cell.Value = Hide-Text $cell.Value } } } }
        elseif ($c -is [System.Windows.Forms.ListView]) { foreach ($it in $c.Items) { foreach ($sub in $it.SubItems) { $sub.Text = Hide-Text $sub.Text } } }
        elseif ($c -is [System.Windows.Forms.ComboBox]) { for ($i = 0; $i -lt $c.Items.Count; $i++) { if ($c.Items[$i] -is [string]) { $c.Items[$i] = Hide-Text $c.Items[$i] } } }
        elseif ($c -is [System.Windows.Forms.StatusStrip]) { foreach ($it in $c.Items) { $it.Text = Hide-Text $it.Text } }
        elseif ($c -is [System.Windows.Forms.TextBox] -or $c -is [System.Windows.Forms.Label] -or $c -is [System.Windows.Forms.GroupBox]) { $c.Text = Hide-Text $c.Text }
    }
}
function Save-FormShot($Frm, [string]$Name) {
    if (-not $Screenshots) { return }
    New-Item -ItemType Directory -Force $Screenshots | Out-Null
    [System.Windows.Forms.Application]::DoEvents()
    $bmp = [System.Drawing.Bitmap]::new($Frm.Width, $Frm.Height)
    $Frm.DrawToBitmap($bmp, [System.Drawing.Rectangle]::new(0, 0, $Frm.Width, $Frm.Height))
    $bmp.Save((Join-Path $Screenshots "$Name.png"), [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
}

function Open-LocalTerminal([string]$Title, [string]$PsCommand) {
    $cmd = "`$Host.UI.RawUI.WindowTitle = 'ServerAdmin: $($Title.Replace("'", "''"))'`nWrite-Host '== $($Title.Replace("'", "''")) ==' -ForegroundColor Cyan`n$PsCommand`nWrite-Host ''`nRead-Host 'Fertig – Enter zum Schliessen'"
    $enc = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($cmd))
    Start-Process pwsh -ArgumentList '-NoProfile', '-EncodedCommand', $enc
}

function Show-ServerEditor($Existing) {
    $f = [System.Windows.Forms.Form]@{ Text = $(if ($Existing) { 'Server bearbeiten' } else { 'Neuer Server' }); Width = 560; Height = 430; StartPosition = 'CenterParent'; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; MinimizeBox = $false; Font = $UiFont }
    $aliases = Get-SshAliases
    $y = 16
    $fields = [ordered]@{}
    foreach ($def in @(
            @('Name', 'Anzeigename', 'z. B. Kundenserver Horde'),
            @('Alias', 'SSH-Alias', 'Name in ~/.ssh/config – vorhandene: ' + (($aliases | Select-Object -First 8) -join ', ')),
            @('Host', 'Host / IP', 'nur noetig, wenn der Alias neu angelegt werden soll'),
            @('User', 'Benutzer', 'z. B. root oder dein Benutzername'),
            @('Port', 'SSH-Port', 'meist 22'),
            @('Ip', 'Oeffentliche IP', 'optional – fuer DNS-Pruefung und Schutzliste'),
            @('Notes', 'Notiz', 'optional'))) {
        $l = [System.Windows.Forms.Label]@{ Text = $def[1]; Left = 14; Top = $y + 3; Width = 130 }
        $t = [System.Windows.Forms.TextBox]@{ Left = 150; Top = $y; Width = 370 }
        $h = [System.Windows.Forms.Label]@{ Text = $def[2]; Left = 150; Top = $y + 25; Width = 370; Height = 16; ForeColor = [System.Drawing.Color]::Gray; Font = [System.Drawing.Font]::new('Segoe UI', 8) }
        $f.Controls.AddRange(@($l, $t, $h)); $fields[$def[0]] = $t; $y += 46
    }
    $fields.Port.Text = '22'; $fields.User.Text = 'root'
    if ($Existing) { $fields.Name.Text = $Existing.Name; $fields.Alias.Text = $Existing.Alias; $fields.Ip.Text = $Existing.Ip; $fields.Notes.Text = $Existing.Notes }
    $ok = [System.Windows.Forms.Button]@{ Text = 'Speichern'; Left = 330; Top = $y + 4; Width = 100; DialogResult = 'OK' }
    $ca = [System.Windows.Forms.Button]@{ Text = 'Abbrechen'; Left = 436; Top = $y + 4; Width = 84; DialogResult = 'Cancel' }
    $f.Controls.AddRange(@($ok, $ca)); $f.AcceptButton = $ok; $f.CancelButton = $ca
    while ($true) {
        if ($f.ShowDialog() -ne 'OK') { return $null }
        $v = @{}; foreach ($k in $fields.Keys) { $v[$k] = $fields[$k].Text.Trim() }
        $err = @()
        if (-not $v.Name) { $err += 'Anzeigename fehlt' }
        if ($v.Alias -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') { $err += 'SSH-Alias: nur Buchstaben, Zahlen, . _ -' }
        $aliasExists = $aliases -contains $v.Alias
        if (-not $aliasExists) {
            if ($v.Host -notmatch '^[A-Za-z0-9][A-Za-z0-9.:-]*$') { $err += 'Host/IP fehlt (Alias ist neu und muss angelegt werden)' }
            if ($v.User -notmatch '^[a-z_][a-z0-9_.-]*$') { $err += 'Benutzer ungueltig' }
            if ($v.Port -notmatch '^\d{1,5}$') { $err += 'Port ungueltig' }
        }
        if ($v.Ip -and $v.Ip -notmatch '^[0-9a-fA-F:.]+$') { $err += 'Oeffentliche IP ungueltig' }
        if ($err) { [System.Windows.Forms.MessageBox]::Show(($err -join "`n"), 'Eingabe pruefen') | Out-Null; continue }
        break
    }
    if (-not $aliasExists) {
        # eigenen SSH-Schluessel fuer ServerAdmin anlegen, falls noch keiner da ist (ohne Passphrase, nur fuer diesen PC)
        if (-not (Test-Path $KeyFile)) {
            New-Item -ItemType Directory -Force (Split-Path $KeyFile) | Out-Null
            & ssh-keygen -q -t ed25519 -N '""' -C "serveradmin@$env:COMPUTERNAME" -f $KeyFile 2>&1 | Out-Null
            if (-not (Test-Path $KeyFile)) { & ssh-keygen -q -t ed25519 -N '' -C "serveradmin@$env:COMPUTERNAME" -f $KeyFile 2>&1 | Out-Null }
        }
        $block = "`nHost $($v.Alias)`n    HostName $($v.Host)`n    User $($v.User)`n    Port $($v.Port)`n    IdentityFile ~/.ssh/$(Split-Path $KeyFile -Leaf)`n    IdentitiesOnly yes`n"
        if (Test-Path $SshConfig) { Copy-Item $SshConfig "$SshConfig.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')" }
        Add-Content -Path $SshConfig -Value $block -Encoding utf8
        if ([System.Windows.Forms.MessageBox]::Show("SSH-Alias '$($v.Alias)' wurde in ~/.ssh/config angelegt.`n`nJetzt den Schluessel auf den Server uebertragen?`n(Es oeffnet sich ein Terminal, dort gibst du EINMAL das Server-Passwort ein.)", 'Schluessel uebertragen', 'YesNo', 'Question') -eq 'Yes') {
            $pub = "$KeyFile.pub"
            Open-LocalTerminal "Schluessel nach $($v.Alias)" "Get-Content '$pub' -Raw | ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new -p $($v.Port) $($v.User)@$($v.Host) 'umask 077; mkdir -p ~/.ssh; cat >> ~/.ssh/authorized_keys; echo Schluessel eingetragen'"
        }
    }
    return [pscustomobject]@{ Name = $v.Name; Alias = $v.Alias; Ip = $v.Ip; Notes = $v.Notes }
}

function Show-ServerPicker {
    $f = [System.Windows.Forms.Form]@{ Text = "ServerAdmin $ToolVersion – Server auswaehlen"; Width = 760; Height = 460; StartPosition = 'CenterScreen'; Font = $UiFont; MinimizeBox = $false }
    $lv = [System.Windows.Forms.ListView]@{ View = 'Details'; FullRowSelect = $true; MultiSelect = $false; Left = 12; Top = 12; Width = 600; Height = 390; Anchor = 'Top,Bottom,Left,Right'; HideSelection = $false }
    $hint = [System.Windows.Forms.Label]@{ Left = 624; Top = 250; Width = 115; Height = 150; Anchor = 'Top,Right'; ForeColor = [System.Drawing.Color]::Gray; Font = [System.Drawing.Font]::new('Segoe UI', 8.5)
        Text = "Noch kein Server?`n`n'Neu…' anklicken, Host, Benutzer und Port eintragen. Das Tool legt SSH-Alias und Schluessel an und uebertraegt ihn (einmal Passwort)." }
    $f.Controls.Add($hint)
    foreach ($c in @(@('Name', 170), @('SSH-Alias', 100), @('IP', 120), @('Notiz', 200))) { [void]$lv.Columns.Add($c[0], $c[1]) }
    $f.Controls.Add($lv)
    $script:pickList = @(Get-Servers)
    $fill = {
        $lv.Items.Clear()
        foreach ($s in $script:pickList) { $it = [System.Windows.Forms.ListViewItem]::new([string]$s.Name); [void]$it.SubItems.Add([string]$s.Alias); [void]$it.SubItems.Add([string]$s.Ip); [void]$it.SubItems.Add([string]$s.Notes); [void]$lv.Items.Add($it) }
        if ($lv.Items.Count) { $lv.Items[0].Selected = $true }
    }
    & $fill
    $mk = { param($t, $y) $b = [System.Windows.Forms.Button]@{ Text = $t; Left = 624; Top = $y; Width = 110; Height = 34; Anchor = 'Top,Right' }; $f.Controls.Add($b); $b }
    $bGo = & $mk 'Verbinden' 12; $bGo.Font = [System.Drawing.Font]::new('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
    $bNew = & $mk 'Neu…' 64; $bEdit = & $mk 'Bearbeiten…' 104; $bDel = & $mk 'Entfernen' 144; $bTest = & $mk 'Verbindung testen' 196
    $script:pickResult = $null
    $sel = { if ($lv.SelectedIndices.Count) { $script:pickList[$lv.SelectedIndices[0]] } else { $null } }
    $bGo.Add_Click({ $s = & $sel; if ($s) { $script:pickResult = $s; $f.Close() } })
    $lv.Add_DoubleClick({ $s = & $sel; if ($s) { $script:pickResult = $s; $f.Close() } })
    $bNew.Add_Click({ $n = Show-ServerEditor $null; if ($n) { $script:pickList += $n; Save-Servers $script:pickList; & $fill } })
    $bEdit.Add_Click({
        $i = if ($lv.SelectedIndices.Count) { $lv.SelectedIndices[0] } else { -1 }; if ($i -lt 0) { return }
        $n = Show-ServerEditor $script:pickList[$i]; if ($n) { $script:pickList[$i] = $n; Save-Servers $script:pickList; & $fill }
    })
    $bDel.Add_Click({
        $i = if ($lv.SelectedIndices.Count) { $lv.SelectedIndices[0] } else { -1 }; if ($i -lt 0) { return }
        if ([System.Windows.Forms.MessageBox]::Show("Server '$($script:pickList[$i].Name)' aus der Liste entfernen?`n(SSH-Konfiguration und Server bleiben unveraendert.)", 'Entfernen', 'YesNo') -eq 'Yes') {
            $script:pickList = @($script:pickList | Where-Object { $_ -ne $script:pickList[$i] }); Save-Servers $script:pickList; & $fill
        }
    })
    $bTest.Add_Click({
        $s = & $sel; if (-not $s) { return }
        $f.Cursor = 'WaitCursor'
        $testRes = Invoke-RemoteSync 'echo "OK $(id -un)@$(hostname) – $(. /etc/os-release 2>/dev/null; echo $PRETTY_NAME)"' $s.Alias
        $f.Cursor = 'Default'
        [System.Windows.Forms.MessageBox]::Show(($testRes -join "`n"), "Test $($s.Alias)") | Out-Null
    })
    $f.AcceptButton = $bGo
    if ($Screenshots) {
        $pt = [System.Windows.Forms.Timer]@{ Interval = 1200 }
        $pt.Add_Tick({ $pt.Stop(); Protect-Form $f; Save-FormShot $f 'auswahl'; $script:pickResult = $null; $f.Close() })
        $f.Add_Shown({ $pt.Start() })
    }
    [void]$f.ShowDialog()
    return $script:pickResult
}

# Server waehlen und verbinden (bei Fehler zurueck zur Auswahl)
while ($true) {
    $prof = if ($Server) { Get-Servers | Where-Object { $_.Alias -eq $Server -or $_.Name -eq $Server } | Select-Object -First 1 } else { Show-ServerPicker }
    $Server = $null
    if (-not $prof) { return }
    $con = Connect-Server $prof
    if ($con.Ok) { break }
    [System.Windows.Forms.MessageBox]::Show("Verbindung zu '$($prof.Name)' ($($prof.Alias)) fehlgeschlagen.`n`n$($con.Output)`n`nIst der SSH-Schluessel auf dem Server eingetragen?", 'Keine Verbindung', 'OK', 'Error') | Out-Null
}
$HostAlias = $script:HostAlias
$ServerIp = $script:ServerIp
$S = if ($script:Caps.ROOT -eq '1') { '' } else { 'sudo ' }

# ---------------------------------------------------------------------------
# Hauptfenster
# ---------------------------------------------------------------------------
$form = [System.Windows.Forms.Form]@{
    Text = "ServerAdmin $ToolVersion – $($script:Profile.Name)  ($HostAlias, $ServerIp)  –  $($script:Caps.OS)"; Width = 1200; Height = 820
    StartPosition = 'CenterScreen'; Font = $UiFont
}

$split = [System.Windows.Forms.SplitContainer]@{ Dock = 'Fill'; Orientation = 'Horizontal'; SplitterDistance = 230 }
$form.Controls.Add($split)

$out = [System.Windows.Forms.TextBox]@{
    Multiline = $true; ScrollBars = 'Both'; WordWrap = $false; ReadOnly = $true; Dock = 'Fill'
    Font = [System.Drawing.Font]::new('Consolas', 10); BackColor = [System.Drawing.Color]::FromArgb(24, 24, 24)
    ForeColor = [System.Drawing.Color]::FromArgb(220, 220, 220)
}
$split.Panel2.Controls.Add($out)

$status = [System.Windows.Forms.StatusStrip]::new()
$statusLabel = [System.Windows.Forms.ToolStripStatusLabel]@{ Text = 'Bereit'; Spring = $true; TextAlign = 'MiddleLeft' }
$capNames = @{ docker = 'Docker'; mailcow = 'Mailcow'; npm = 'Nginx Proxy Manager'; nginx = 'nginx'; apache = 'Apache'; postfix = 'Postfix'; dovecot = 'Dovecot'; exim = 'Exim'; fail2ban = 'fail2ban'; ufw = 'ufw'; nft = 'nftables'; certbot = 'certbot'; horde = 'Horde'; roundcube = 'Roundcube'; permlist = 'Sperrliste' }
$capText = ($script:CapList | Where-Object { $capNames.ContainsKey($_) } | ForEach-Object { $capNames[$_] }) -join ', '
$sudoText = if ($script:Caps.ROOT -eq '1') { 'root' } elseif ($script:CapList -contains 'sudo') { 'sudo ohne Passwort' } else { 'sudo mit Passwort' }
$capLabel = [System.Windows.Forms.ToolStripStatusLabel]@{ Text = "Erkannt: $capText  |  $sudoText$(if ($script:Caps.PANEL) { "  |  Panel: $($script:Caps.PANEL)" })" }
[void]$status.Items.Add($statusLabel); [void]$status.Items.Add($capLabel)
$form.Controls.Add($status)

$tabs = [System.Windows.Forms.TabControl]@{ Dock = 'Fill' }
$split.Panel1.Controls.Add($tabs)
$script:tip = [System.Windows.Forms.ToolTip]::new()

$script:TabFlows = @{}      # Button-Tabs: TabPage -> FlowLayoutPanel (fuer automatische Hoehe)
$script:SplitUser = @{}     # vom Nutzer per Maus gesetzte Trennerposition je Tab
$script:SplitBusy = $false

function New-Tab([string]$Title) {
    $tp = [System.Windows.Forms.TabPage]@{ Text = $Title; Padding = [System.Windows.Forms.Padding]::new(6) }
    $flow = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; AutoScroll = $true; WrapContents = $true }
    $tp.Controls.Add($flow); [void]$tabs.TabPages.Add($tp)
    $script:TabFlows[$tp] = $flow
    return $flow
}

# Ausgabebereich automatisch so gross wie moeglich:
#  - Button-Tabs: oben nur so hoch wie die Buttons, Rest fuer die Ausgabe
#  - Listen-Tabs (Sperren, Katalog, Angriffe): Liste gross, Ausgabe ca. 25 %
#  - Hat der Nutzer den Trenner selbst verschoben, gilt seine Position fuer diesen Tab
function Set-SplitForTab {
    $tp = $tabs.SelectedTab; if (-not $tp) { return }
    $h = $split.Height; if ($h -lt 200) { return }
    if ($script:SplitUser.ContainsKey($tp)) { $d = $script:SplitUser[$tp] }
    elseif ($script:TabFlows.ContainsKey($tp)) {
        $flow = $script:TabFlows[$tp]; $flow.PerformLayout()
        $bottom = 0; foreach ($c in $flow.Controls) { if ($c.Visible) { $bottom = [Math]::Max($bottom, $c.Bottom + $c.Margin.Bottom) } }
        $d = $tabs.DisplayRectangle.Top + $tp.Padding.Vertical + $bottom + 10
    } else { $d = [int]($h * 0.72) }
    $d = [Math]::Max(110, [Math]::Min($d, $h - 120))
    $script:SplitBusy = $true
    try { $split.SplitterDistance = $d } catch {}
    $script:SplitBusy = $false
}
$split.Add_SplitterMoved({ if (-not $script:SplitBusy -and $tabs.SelectedTab) { $script:SplitUser[$tabs.SelectedTab] = $split.SplitterDistance } })
$split.Add_DoubleClick({ if ($tabs.SelectedTab) { [void]$script:SplitUser.Remove($tabs.SelectedTab); Set-SplitForTab } })
$form.Add_Resize({ Set-SplitForTab })

function Add-Button($Panel, [string]$Text, [scriptblock]$OnClick, [string]$Tip = '', [switch]$Danger, [string[]]$Need = @()) {
    $b = [System.Windows.Forms.Button]@{ Text = $Text; Width = 210; Height = 44; Margin = [System.Windows.Forms.Padding]::new(4) }
    if ($Danger) { $b.BackColor = [System.Drawing.Color]::FromArgb(255, 235, 230) }
    $b.Add_Click($OnClick)
    if ($Need -and -not (Test-Cap $Need)) {
        $b.Enabled = $false
        $Tip = "Auf diesem Server nicht verfuegbar (benoetigt: $(($Need | ForEach-Object { ($_.Split('|') | ForEach-Object { if ($capNames.ContainsKey($_)) { $capNames[$_] } else { $_ } }) -join ' oder ' }) -join ' + '))"
        $p = [System.Windows.Forms.Panel]@{ Width = $b.Width + 8; Height = $b.Height + 8; Margin = [System.Windows.Forms.Padding]::new(0) }
        $b.Left = 4; $b.Top = 4; $p.Controls.Add($b); $script:tip.SetToolTip($p, $Tip)
        [void]$Panel.Controls.Add($p)
        return $b
    }
    if ($Tip) { $script:tip.SetToolTip($b, $Tip) }
    [void]$Panel.Controls.Add($b)
    return $b
}

function Confirm-Action([string]$Text) {
    return [System.Windows.Forms.MessageBox]::Show($Text, 'Bitte bestaetigen', 'YesNo', 'Question') -eq 'Yes'
}

function Read-Input([string]$Prompt, [string]$Default = '') {
    $f = [System.Windows.Forms.Form]@{ Text = 'Eingabe'; Width = 460; Height = 170; StartPosition = 'CenterParent'; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; MinimizeBox = $false; Font = $UiFont }
    $l = [System.Windows.Forms.Label]@{ Text = $Prompt; Left = 12; Top = 12; Width = 420 }
    $t = [System.Windows.Forms.TextBox]@{ Text = $Default; Left = 12; Top = 40; Width = 420 }
    $ok = [System.Windows.Forms.Button]@{ Text = 'OK'; Left = 266; Top = 76; Width = 80; DialogResult = 'OK' }
    $ca = [System.Windows.Forms.Button]@{ Text = 'Abbrechen'; Left = 352; Top = 76; Width = 80; DialogResult = 'Cancel' }
    $f.Controls.AddRange(@($l, $t, $ok, $ca)); $f.AcceptButton = $ok; $f.CancelButton = $ca
    if ($f.ShowDialog($form) -eq 'OK') { return $t.Text.Trim() } else { return $null }
}

# --- asynchroner SSH-Lauf, Ausgabe wird per Timer ins Fenster geschrieben ---
$script:Proc = $null; $script:Tasks = @{}; $script:OnDone = $null

function Start-Remote([string]$Title, [string]$Script, [scriptblock]$OnDone = $null) {
    if ($script:Proc) { [System.Windows.Forms.MessageBox]::Show('Es laeuft noch eine Aktion – bitte warten.') | Out-Null; return }
    $out.Clear()
    $out.AppendText("### $Title   [$($script:Profile.Name)]   ($(Get-Date -Format 'dd.MM.yyyy HH:mm:ss'))`r`n`r`n")
    $statusLabel.Text = "Laeuft: $Title ..."
    $form.Cursor = 'AppStarting'
    $p = New-SshProcess $HostAlias
    $p.StandardInput.Write($Script.Replace("`r`n", "`n"))
    $p.StandardInput.Close()
    $script:Proc = $p
    $script:OnDone = $OnDone
    $script:Tasks = @{ Out = $p.StandardOutput.ReadLineAsync(); Err = $p.StandardError.ReadLineAsync() }
}

$timer = [System.Windows.Forms.Timer]@{ Interval = 100 }
$timer.Add_Tick({
    if (-not $script:Proc) { return }
    $sb = [System.Text.StringBuilder]::new()
    foreach ($k in @('Out', 'Err')) {
        $t = $script:Tasks[$k]
        while ($t -and $t.IsCompleted) {
            $line = $t.Result
            if ($null -eq $line) { $t = $null; break }
            [void]$sb.Append($line).Append("`r`n")
            $t = if ($k -eq 'Out') { $script:Proc.StandardOutput.ReadLineAsync() } else { $script:Proc.StandardError.ReadLineAsync() }
        }
        $script:Tasks[$k] = $t
    }
    if ($sb.Length) { $out.AppendText($sb.ToString()) }
    if (-not $script:Tasks.Out -and -not $script:Tasks.Err) {
        $script:Proc.WaitForExit()
        $code = $script:Proc.ExitCode
        $script:Proc.Dispose(); $script:Proc = $null
        $form.Cursor = 'Default'
        $statusLabel.Text = if ($code -eq 0) { "Fertig ($(Get-Date -Format 'HH:mm:ss'))" } else { "Beendet mit Fehlercode $code ($(Get-Date -Format 'HH:mm:ss'))" }
        if ($code -eq 255) { $out.AppendText("`r`n!! SSH-Verbindung fehlgeschlagen. Ist der Server erreichbar?`r`n") }
        if ($script:OnDone) { $cb = $script:OnDone; $script:OnDone = $null; & $cb }
    }
})
$timer.Start()

# --- Aktionen mit sudo/Interaktion: eigenes Terminal ---
function Open-Terminal([string]$Title, [string]$RemoteCmd) {
    $cmd = @"
`$Host.UI.RawUI.WindowTitle = 'ServerAdmin: $($Title.Replace("'", "''")) – $($script:Profile.Name.Replace("'", "''"))'
Write-Host '== $($Title.Replace("'", "''")) ==   Server: $($script:Profile.Name.Replace("'", "''")) ($HostAlias)' -ForegroundColor Cyan
Write-Host 'Befehl auf dem Server: $($RemoteCmd.Replace("'", "''"))' -ForegroundColor DarkGray
Write-Host ''
ssh -t $HostAlias '$($RemoteCmd.Replace("'", "''"))'
Write-Host ''
Read-Host 'Fertig – Enter zum Schliessen'
"@
    $enc = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($cmd))
    Start-Process pwsh -ArgumentList '-NoProfile', '-EncodedCommand', $enc
    $statusLabel.Text = "Terminal geoeffnet: $Title"
}

$pkgUpgradeCmd = switch ($script:Caps.PKG) { 'apt' { "${S}apt update && ${S}apt upgrade" } 'dnf' { "${S}dnf upgrade" } 'yum' { "${S}yum update" } default { 'echo Paketmanager unbekannt' } }

# ---------------------------------------------------------------------------
# Tab: Gesundheit
# ---------------------------------------------------------------------------
$p1 = New-Tab 'Gesundheit'
Add-Button $p1 'Gesundheitscheck' { Start-Remote 'Gesundheitscheck' (Get-RemoteScript 'Health') } 'Last, Speicher, Updates, Dienste, Container, Zertifikate' | Out-Null
Add-Button $p1 'Programm-Updates pruefen' { Start-Remote 'Programm-Updates' (Get-RemoteScript 'AppUpdates') } 'Mailcow-Version, Container-Images und Server-Programme (nginx, Apache, Postfix, PHP, Horde ...) – laedt nichts herunter' | Out-Null
Add-Button $p1 'System-Pakete anzeigen' { Start-Remote 'Updates' (Get-RemoteScript 'Updates') } | Out-Null
Add-Button $p1 'Ressourcen pro Container' { Start-Remote 'Container-Ressourcen' (Get-RemoteScript 'ContainerStats') } -Need 'docker' | Out-Null
Add-Button $p1 'System-Updates installieren' {
    if (Confirm-Action "Paket-Updates im Terminal ausfuehren?`n$pkgUpgradeCmd") {
        Open-Terminal 'System-Updates' "$pkgUpgradeCmd && { [ -f /var/run/reboot-required ] && echo NEUSTART ERFORDERLICH || echo Kein Neustart noetig; }"
    }
} 'Oeffnet ein Terminal' -Danger | Out-Null
Add-Button $p1 'Webserver pruefen + neu laden' {
    $cmds = @()
    if (Test-Cap 'nginx') { $cmds += "${S}nginx -t && ${S}systemctl reload nginx && echo nginx neu geladen" }
    if (Test-Cap 'apache') { $cmds += "{ command -v apache2ctl >/dev/null && ${S}apache2ctl configtest && ${S}systemctl reload apache2 || { ${S}apachectl configtest && ${S}systemctl reload httpd; }; } && echo Apache neu geladen" }
    if (Confirm-Action "Konfiguration pruefen und Webserver ohne Unterbrechung neu laden (reload)?") { Open-Terminal 'Webserver neu laden' ($cmds -join '; ') }
} 'nginx -t / apachectl configtest, danach reload' -Danger -Need 'nginx|apache' | Out-Null
Add-Button $p1 'Server neu starten' {
    if (Confirm-Action "Server $($script:Profile.Name) ($HostAlias) wirklich NEU STARTEN?`nAlle Dienste sind ca. 2-5 Minuten weg.") {
        Open-Terminal 'Neustart' "${S}reboot"
    }
} -Danger | Out-Null

# ---------------------------------------------------------------------------
# Tab: Zertifikate & Mail
# ---------------------------------------------------------------------------
# Blacklist-Check (DNSBL) - laeuft lokal ueber den Resolver des PCs (im Rechenzentrum blocken viele Listen die Abfrage)
function Invoke-BlacklistCheck([string]$ip) {
    $zones = @(
        @{ Z = 'zen.spamhaus.org';       N = 'Spamhaus ZEN';  U = 'https://check.spamhaus.org/' }
        @{ Z = 'b.barracudacentral.org'; N = 'Barracuda';     U = 'https://www.barracudacentral.org/rbl/removal-request' }
        @{ Z = 'bl.spamcop.net';         N = 'SpamCop';       U = 'https://www.spamcop.net/bl.shtml (laeuft nach ~24 h automatisch ab)' }
        @{ Z = 'dnsbl.sorbs.net';        N = 'SORBS';         U = 'https://www.sorbs.net/' }
        @{ Z = 'ix.dnsbl.manitu.net';    N = 'NiX Spam';      U = 'https://www.nixspam.net/ (laeuft automatisch ab)' }
        @{ Z = 'psbl.surriel.com';       N = 'PSBL';          U = 'https://psbl.org/remove' }
        @{ Z = 'dnsbl-1.uceprotect.net'; N = 'UCEPROTECT L1'; U = 'https://www.uceprotect.net/en/rblcheck.php' }
        @{ Z = 'cbl.abuseat.org';        N = 'CBL / abuseat'; U = 'https://check.spamhaus.org/' }
        @{ Z = 'all.s5h.net';            N = 's5h';           U = 'https://www.s5h.net/' }
    )
    $out.Clear()
    $out.AppendText("### Blacklist-Check   $ip   ($(Get-Date -Format 'dd.MM.yyyy HH:mm'))`r`n`r`n")
    $form.Cursor = 'WaitCursor'; $statusLabel.Text = "Blacklist-Check $ip ..."
    try {
        $ptr = ''
        try { $ptr = (Resolve-DnsName -Type PTR $ip -ErrorAction Stop | Where-Object { $_.Type -eq 'PTR' }).NameHost | Select-Object -First 1 } catch {}
        if ($ptr) {
            $fc = 'Name loest nicht auf'
            try { $fwd = (Resolve-DnsName -Type A $ptr -ErrorAction Stop | Where-Object { $_.Type -eq 'A' }).IPAddress; $fc = if ($fwd -contains $ip) { 'ok (passt zur IP)' } else { "zeigt auf $($fwd -join ',')" } } catch {}
            $out.AppendText("PTR (Reverse-DNS): $ptr   [FCrDNS: $fc]`r`n`r`n")
        } else {
            $out.AppendText("PTR (Reverse-DNS): KEINER gesetzt  -  viele Mailserver lehnen Absender ohne PTR grundsaetzlich ab!`r`n`r`n")
        }
        $rev = ($ip.Split('.')[3..0]) -join '.'
        $listed = @(); $blocked = 0
        foreach ($z in $zones) {
            $res = $null
            try { $res = (Resolve-DnsName -Type A "$rev.$($z.Z)" -DnsOnly -QuickTimeout -ErrorAction Stop | Where-Object { $_.Type -eq 'A' }).IPAddress } catch {}
            if (-not $res) { $out.AppendText("OK           $($z.N)`r`n") }
            elseif (($res -join ',') -match '^127\.255\.255\.') { $out.AppendText("--           $($z.N)  (nicht pruefbar - Resolver blockiert)`r`n"); $blocked++ }
            else { $out.AppendText("!! GELISTET  $($z.N)  (Code $($res -join ','))`r`n       -> Delisting: $($z.U)`r`n"); $listed += $z.N }
            $out.Refresh()
        }
        $out.AppendText("`r`n")
        if ($listed.Count -eq 0) { $out.AppendText("Ergebnis: SAUBER - auf keiner der $($zones.Count) geprueften Listen.$(if($blocked){" ($blocked nicht pruefbar)"})`r`n") }
        else { $out.AppendText("Ergebnis: auf $($listed.Count) Liste(n) GELISTET: $($listed -join ', ').`r`nDelisting ueber die Links oben (meist kostenlos). Wichtig: zuerst die Ursache abstellen (offenes Relay? gehacktes Konto? Spam ueber PHP/Webformular?), sonst folgt die naechste Listung.`r`n") }
    } finally { $form.Cursor = 'Default'; $statusLabel.Text = "Blacklist-Check fertig ($(Get-Date -Format 'HH:mm'))" }
}

$p2 = New-Tab 'Zertifikate & Mail'
Add-Button $p2 'Zertifikate pruefen' { Start-Remote 'Zertifikate' (Get-RemoteScript 'Certs') } 'Findet alle Hostnamen aus NPM, nginx, Apache und Mailcow und prueft das ausgelieferte Zertifikat' | Out-Null
Add-Button $p2 'Mail-Warteschlange' { Start-Remote 'Mail-Warteschlange' (Get-RemoteScript 'MailQueue') } -Need 'mailcow|postfix|exim' | Out-Null
Add-Button $p2 'Zustellungen / Fehler' { Start-Remote 'Mail-Zustellungen' (Get-RemoteScript 'MailLog') } 'Gesendet / zurueckgestellt / abgelehnt' -Need 'mailcow|postfix' | Out-Null
Add-Button $p2 'Warteschlange erneut senden' {
    if (Confirm-Action 'Alle wartenden Mails jetzt erneut zustellen (postqueue -f)?') { Start-Remote 'Warteschlange senden' (Get-RemoteScript 'MailFlush') }
} -Danger -Need 'mailcow|postfix' | Out-Null
Add-Button $p2 'DNS-Check Mail-Domain' {
    $d = Read-Input 'Domain pruefen (MX, SPF, DKIM, DMARC, SRV, PTR):' ''
    if (-not $d) { return }
    if ($d -notmatch '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$') { [System.Windows.Forms.MessageBox]::Show('Ungueltiger Domainname.') | Out-Null; return }
    Start-Remote "DNS-Check $d" (Get-RemoteScript 'DnsCheck' @{ D = $d })
} | Out-Null
Add-Button $p2 'Blacklist-Check (IP)' {
    $ip = Read-Input 'IP gegen Spam-Blacklists pruefen (leer = dieser Server):' $ServerIp
    if ($null -eq $ip) { return }
    if (-not $ip) { $ip = $ServerIp }
    if ($ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { [System.Windows.Forms.MessageBox]::Show('Bitte eine IPv4-Adresse eingeben (z. B. 138.201.242.126).') | Out-Null; return }
    Invoke-BlacklistCheck $ip
} 'Prueft die IP gegen die wichtigsten DNSBLs (Spamhaus, Barracuda, SpamCop ...), zeigt Reverse-DNS/FCrDNS und Delisting-Links' | Out-Null
Add-Button $p2 'Mailcow sichern + aktualisieren' {
    $mcd = $script:Caps.MAILCOW_DIR
    if ($mcd -notmatch '^/[A-Za-z0-9_./-]+$') { return }
    if (Confirm-Action "Mailcow-Update im Terminal starten?`nZuerst komplette Sicherung nach /opt/backup, dann update.sh (ggf. zweimal ausfuehren).`nMail ist dabei kurz nicht erreichbar.") {
        Open-Terminal 'Mailcow-Update' "cd $mcd && ${S}mkdir -p /opt/backup && ${S}MAILCOW_BACKUP_LOCATION=/opt/backup ./helper-scripts/backup_and_restore.sh backup all && ${S}./update.sh"
    }
} -Danger -Need 'mailcow' | Out-Null

# ---------------------------------------------------------------------------
# Tab: Container
# ---------------------------------------------------------------------------
$p3 = New-Tab 'Container'
$combo = [System.Windows.Forms.ComboBox]@{ Width = 430; DropDownStyle = 'DropDownList'; Margin = [System.Windows.Forms.Padding]::new(4, 14, 4, 4) }
[void]$p3.Controls.Add($combo)
$script:Containers = @{}

function Update-ContainerList {
    if (-not (Test-Cap 'docker')) { return }
    $sel = $combo.SelectedItem
    $combo.Items.Clear(); $script:Containers = @{}
    $lines = Invoke-RemoteSync (Get-RemoteScript 'ContainerList')
    foreach ($l in $lines) {
        $parts = "$l".Split('|')
        if ($parts.Count -lt 3) { continue }
        $label = "{0}   [{1}]" -f $parts[0], $parts[1]
        $script:Containers[$label] = @{ Name = $parts[0]; Dir = $parts[2] }
        [void]$combo.Items.Add($label)
    }
    if ($sel -and $combo.Items.Contains($sel)) { $combo.SelectedItem = $sel } elseif ($combo.Items.Count) { $combo.SelectedIndex = 0 }
    $statusLabel.Text = "$($combo.Items.Count) Container geladen"
}

function Get-Selected {
    if (-not $combo.SelectedItem) { [System.Windows.Forms.MessageBox]::Show('Bitte zuerst einen Container auswaehlen (ggf. "Liste laden").') | Out-Null; return $null }
    $c = $script:Containers[$combo.SelectedItem]
    if ($c.Name -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') { return $null }
    return $c
}

Add-Button $p3 'Liste laden' { Update-ContainerList } -Need 'docker' | Out-Null
Add-Button $p3 'Info' { $c = Get-Selected; if ($c) { Start-Remote "Info $($c.Name)" (Get-RemoteScript 'ContainerInfo' @{ C = $c.Name }) } } -Need 'docker' | Out-Null
Add-Button $p3 'Logs (200 Zeilen)' { $c = Get-Selected; if ($c) { Start-Remote "Logs $($c.Name)" (Get-RemoteScript 'ContainerLogs' @{ C = $c.Name }) } } -Need 'docker' | Out-Null
Add-Button $p3 'Neu starten' {
    $c = Get-Selected
    if ($c -and (Confirm-Action "Container $($c.Name) neu starten?")) { Start-Remote "Neustart $($c.Name)" (Get-RemoteScript 'ContainerRestart' @{ C = $c.Name }) { Update-ContainerList } }
} -Danger -Need 'docker' | Out-Null
Add-Button $p3 'Stoppen' {
    $c = Get-Selected
    if ($c -and (Confirm-Action "Container $($c.Name) STOPPEN?`nDer Dienst ist danach nicht mehr erreichbar.")) { Start-Remote "Stopp $($c.Name)" (Get-RemoteScript 'ContainerStop' @{ C = $c.Name }) { Update-ContainerList } }
} -Danger -Need 'docker' | Out-Null
Add-Button $p3 'Starten' {
    $c = Get-Selected
    if ($c) { Start-Remote "Start $($c.Name)" (Get-RemoteScript 'ContainerStart' @{ C = $c.Name }) { Update-ContainerList } }
} -Need 'docker' | Out-Null
Add-Button $p3 'Projekt aktualisieren (pull + up)' {
    $c = Get-Selected; if (-not $c) { return }
    if (-not $c.Dir) { [System.Windows.Forms.MessageBox]::Show("$($c.Name) gehoert zu keinem Compose-Projekt.") | Out-Null; return }
    if ($script:Caps.MAILCOW_DIR -and $c.Dir -eq $script:Caps.MAILCOW_DIR) { [System.Windows.Forms.MessageBox]::Show('Mailcow bitte ueber "Mailcow sichern + aktualisieren" im Tab "Zertifikate & Mail" updaten.') | Out-Null; return }
    if ($c.Dir -notmatch '^/[A-Za-z0-9_./-]+$') { return }
    if (Confirm-Action "Alle Container im Projekt $($c.Dir) auf die neuesten Images aktualisieren und neu erstellen?`nDie compose-Datei wird vorher gesichert (.bak-Datum).") {
        Start-Remote "Update $($c.Dir)" (Get-RemoteScript 'ProjectUpdate' @{ DIR = $c.Dir }) { Update-ContainerList }
    }
} -Danger -Need 'docker' | Out-Null
Add-Button $p3 'Neuen Dienst bereitstellen…' { Show-NewServiceDialog @{} } "Legt $($script:Caps.STACK_ROOT)/<name> mit docker-compose.yml im NPM-Netz an" -Need 'docker', 'npm' | Out-Null

function ConvertTo-Slug([string]$s) { $x = ($s.ToLower() -replace '[^a-z0-9]+', '-').Trim('-'); if ($x.Length -gt 31) { $x = $x.Substring(0, 31).Trim('-') }; if ($x.Length -lt 2) { $x = "app-$x" }; return $x }

# Prefill-Schluessel: Name, Image, Port, Volumes (Zeilen), Env (Zeilen), Info (Text), Title
function Show-NewServiceDialog([hashtable]$Prefill) {
    $root = $script:Caps.STACK_ROOT; $net = $script:Caps.NPM_NET
    $title = if ($Prefill.Title) { "App installieren: $($Prefill.Title)" } else { 'Neuen Dienst bereitstellen' }
    $f = [System.Windows.Forms.Form]@{ Text = "$title  –  $($script:Profile.Name)"; Width = 700; Height = 720; StartPosition = 'CenterParent'; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; MinimizeBox = $false; Font = $UiFont }
    function Add-Field([string]$Label, [string]$Hint, [int]$H = 24) {
        $l = [System.Windows.Forms.Label]@{ Text = $Label; Left = 12; Top = $script:y; Width = 170; Height = 22 }
        $t = [System.Windows.Forms.TextBox]@{ Left = 186; Top = $script:y; Width = 480; Height = $H; Multiline = ($H -gt 24); ScrollBars = $(if ($H -gt 24) { 'Vertical' } else { 'None' }); WordWrap = $false }
        if ($H -gt 24) { $t.Font = [System.Drawing.Font]::new('Consolas', 9) }
        $hl = [System.Windows.Forms.Label]@{ Text = $Hint; Left = 186; Top = $script:y + $H + 2; Width = 480; Height = 32; ForeColor = [System.Drawing.Color]::Gray; Font = [System.Drawing.Font]::new('Segoe UI', 8) }
        $f.Controls.AddRange(@($l, $t, $hl)); $script:y += $H + 38
        return $t
    }
    $script:y = 12
    if ($Prefill.Info) {
        $info = [System.Windows.Forms.Label]@{ Text = $Prefill.Info; Left = 12; Top = $script:y; Width = 654; Height = 48; ForeColor = [System.Drawing.Color]::DarkSlateGray }
        $f.Controls.Add($info); $script:y += 54
    }
    $tName  = Add-Field 'Name' 'klein, a-z 0-9 - (= Ordner, Containername, NPM-Ziel)'
    $tImage = Add-Field 'Docker-Image' 'z. B. louislam/uptime-kuma:1'
    $tPort  = Add-Field 'Web-Port im Container' 'Port der Web-Oberflaeche – wird NICHT nach aussen geoeffnet, sondern im NPM als Ziel eingetragen'
    $tVol   = Add-Field 'Volumes' "eine Zeile pro Pfad im Container (z. B. /config) -> wird nach $root/<name>/data/... gelegt`nerlaubt auch: /etc/localtime:/etc/localtime:ro  bzw. /var/run/docker.sock:/var/run/docker.sock" 90
    $tEnv   = Add-Field 'Umgebungsvariablen' 'eine pro Zeile: KEY=Wert  – Werte aus dem Katalog bitte pruefen!' 120
    $tPub   = Add-Field 'Oeffentliche Ports' 'optional, nur wenn noetig (z. B. 2222:22 fuer SSH) – Format host:container[/udp], eine pro Zeile' 44
    $tName.Text = [string]$Prefill.Name; $tImage.Text = [string]$Prefill.Image; $tPort.Text = [string]$Prefill.Port
    $tVol.Text = (@($Prefill.Volumes) -join "`r`n"); $tEnv.Text = (@($Prefill.Env) -join "`r`n")
    $ok = [System.Windows.Forms.Button]@{ Text = 'Installieren'; Left = 470; Top = $script:y + 4; Width = 110; DialogResult = 'OK' }
    $ca = [System.Windows.Forms.Button]@{ Text = 'Abbrechen'; Left = 586; Top = $script:y + 4; Width = 80; DialogResult = 'Cancel' }
    $f.Controls.AddRange(@($ok, $ca)); $f.CancelButton = $ca
    $f.Height = $script:y + 90
    while ($true) {
        if ($f.ShowDialog($form) -ne 'OK') { return }
        $name = $tName.Text.Trim(); $image = $tImage.Text.Trim(); $port = $tPort.Text.Trim()
        $errors = @(); $warn = @()
        if ($name -notmatch '^[a-z0-9][a-z0-9-]{1,30}$') { $errors += 'Name: nur a-z, 0-9 und -, 2-31 Zeichen' }
        if ($image -notmatch '^[a-z0-9][A-Za-z0-9./:_@-]*$') { $errors += 'Image: ungueltig' }
        if ($port -notmatch '^\d{1,5}$' -or [int]$port -lt 1 -or [int]$port -gt 65535) { $errors += 'Web-Port: 1-65535' }
        if ($net -notmatch '^[A-Za-z0-9_.-]+$') { $errors += 'NPM-Netzwerk nicht erkannt' }
        $volLines = @(); $dirs = @()
        foreach ($v in @($tVol.Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
            if ($v -match '^(/[A-Za-z0-9_./-]*?)(:ro|:rw)?$') {
                $slug = ($Matches[1].Trim('/') -replace '[^A-Za-z0-9_.-]+', '-'); if (-not $slug) { $slug = 'root' }
                $volLines += "./data/${slug}:$($Matches[1])$($Matches[2])"; $dirs += $slug
            } elseif ($v -match '^(/etc/localtime|/etc/timezone|/var/run/docker\.sock):(/[A-Za-z0-9_./-]+)(:ro|:rw)?$') {
                $volLines += $v
                if ($Matches[1] -eq '/var/run/docker.sock') { $warn += 'Die App bekommt Zugriff auf Docker (/var/run/docker.sock) – das entspricht root-Rechten auf dem Server!' }
            } else { $errors += "Volume nicht erlaubt: $v" }
        }
        $envLines = @($tEnv.Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^#' })
        foreach ($e in $envLines) { if ($e -notmatch '^[A-Za-z_][A-Za-z0-9_.]*=') { $errors += "Variable ungueltig: $e" } }
        $pubLines = @($tPub.Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        foreach ($p in $pubLines) {
            if ($p -notmatch '^\d{1,5}:\d{1,5}(/(tcp|udp))?$') { $errors += "Port ungueltig: $p" }
            elseif ($p -match '^(80|443|81|25|465|587|993|995|143|110|4190|22):') { $errors += "Port $p ist bereits belegt (Web/Mail/SSH)" }
        }
        if ($pubLines) { $warn += "Diese Ports werden oeffentlich erreichbar (Docker umgeht die Firewall): $($pubLines -join ', ')" }
        if ($errors) { [System.Windows.Forms.MessageBox]::Show(($errors -join "`n"), 'Eingabe pruefen') | Out-Null; continue }
        break
    }

    $yaml = [System.Text.StringBuilder]::new()
    [void]$yaml.AppendLine('services:')
    [void]$yaml.AppendLine("  ${name}:")
    [void]$yaml.AppendLine("    image: $image")
    [void]$yaml.AppendLine("    container_name: $name")
    [void]$yaml.AppendLine('    restart: unless-stopped')
    if ($envLines) {
        [void]$yaml.AppendLine('    environment:')
        foreach ($e in $envLines) { $k, $v = $e.Split('=', 2); [void]$yaml.AppendLine("      ${k}: '$($v.Replace("'", "''"))'") }
    }
    if ($volLines) { [void]$yaml.AppendLine('    volumes:'); foreach ($v in $volLines) { [void]$yaml.AppendLine("      - $v") } }
    if ($pubLines) { [void]$yaml.AppendLine('    ports:'); foreach ($p in $pubLines) { [void]$yaml.AppendLine("      - `"$p`"") } }
    [void]$yaml.AppendLine('    networks:'); [void]$yaml.AppendLine("      - $net")
    [void]$yaml.AppendLine('networks:'); [void]$yaml.AppendLine("  ${net}:"); [void]$yaml.AppendLine('    external: true')
    $yamlText = $yaml.ToString().Replace("`r`n", "`n")

    $warnText = if ($warn) { "`n!! " + ($warn -join "`n!! ") + "`n" } else { '' }
    if (-not (Confirm-Action "Auf $($script:Profile.Name) wird in $root/$name angelegt und gestartet:`n`n$yamlText$warnText`nDer Zugriff auf die Web-Oberflaeche laeuft ueber den Nginx Proxy Manager.")) { return }

    $b64 = [Convert]::ToBase64String([System.Text.UTF8Encoding]::new($false).GetBytes($yamlText))
    $script:NewSvcName = $name; $script:NewSvcPort = $port
    Start-Remote "Installation $name" (Get-RemoteScript 'NewService' @{ N = $name; B64 = $b64; DIRS = ($dirs | Select-Object -Unique) -join ' ' }) {
        Show-NpmHint $script:NewSvcName $script:NewSvcPort
        Update-ContainerList
    }
}

function Show-NpmHint([string]$Target, [string]$Port) {
    $scheme = if ($Port -in @('443', '8443', '9443')) { 'https' } else { 'http' }
    $out.AppendText(@"

==========================================================================
NAECHSTE SCHRITTE
1. DNS: A-Record  <subdomain>  ->  $ServerIp  anlegen (bei Wildcard-DNS nicht noetig)
2. Nginx Proxy Manager -> Proxy Hosts -> Add Proxy Host
     Domain:            <subdomain>.<domain>
     Scheme:            $scheme
     Forward Hostname:  $Target
     Forward Port:      $Port
     Block Common Exploits an, Websockets Support an (falls benoetigt)
     SSL: Request new certificate, Force SSL, HTTP/2
     KEINE Custom Location fuer /.well-known/acme-challenge anlegen!
3. Die App beim ersten Aufruf sofort einrichten (Admin-Konto anlegen) –
   bis dahin kann sie jeder erreichen, der die Adresse kennt.
==========================================================================
"@.Replace("`n", "`r`n"))
}

# Stack (mehrere Container, eigene compose-Datei aus dem Katalog)
function Show-StackDialog([string]$Title, [string]$Name, [string]$Compose, [string[]]$EnvList, [string]$Info) {
    $root = $script:Caps.STACK_ROOT
    $f = [System.Windows.Forms.Form]@{ Text = "Stack installieren: $Title  –  $($script:Profile.Name)"; Width = 820; Height = 760; StartPosition = 'CenterParent'; Font = $UiFont; MinimizeBox = $false }
    $lInfo = [System.Windows.Forms.Label]@{ Text = $Info; Left = 12; Top = 10; Width = 780; Height = 44; ForeColor = [System.Drawing.Color]::DarkSlateGray }
    $lName = [System.Windows.Forms.Label]@{ Text = 'Name (Ordner)'; Left = 12; Top = 62; Width = 120 }
    $tName = [System.Windows.Forms.TextBox]@{ Left = 140; Top = 58; Width = 250; Text = $Name }
    $lC = [System.Windows.Forms.Label]@{ Text = 'docker-compose.yml aus dem Katalog (pruefen, ggf. anpassen):'; Left = 12; Top = 94; Width = 780 }
    $tC = [System.Windows.Forms.TextBox]@{ Left = 12; Top = 116; Width = 780; Height = 380; Multiline = $true; ScrollBars = 'Both'; WordWrap = $false; Font = [System.Drawing.Font]::new('Consolas', 9); Text = $Compose.Replace("`r`n", "`n").Replace("`n", "`r`n") }
    $lE = [System.Windows.Forms.Label]@{ Text = '.env – Variablen (KEY=Wert, Passwoerter unbedingt aendern!):'; Left = 12; Top = 504; Width = 780 }
    $tE = [System.Windows.Forms.TextBox]@{ Left = 12; Top = 526; Width = 780; Height = 120; Multiline = $true; ScrollBars = 'Vertical'; Font = [System.Drawing.Font]::new('Consolas', 9); Text = (@($EnvList) -join "`r`n") }
    $lHint = [System.Windows.Forms.Label]@{ Text = 'Veroeffentlichte Ports werden automatisch entfernt; Dienste mit Ports kommen ins NPM-Netz.'; Left = 12; Top = 652; Width = 560; ForeColor = [System.Drawing.Color]::Gray }
    $ok = [System.Windows.Forms.Button]@{ Text = 'Installieren'; Left = 590; Top = 672; Width = 110; DialogResult = 'OK' }
    $ca = [System.Windows.Forms.Button]@{ Text = 'Abbrechen'; Left = 706; Top = 672; Width = 86; DialogResult = 'Cancel' }
    $f.Controls.AddRange(@($lInfo, $lName, $tName, $lC, $tC, $lE, $tE, $lHint, $ok, $ca)); $f.CancelButton = $ca
    while ($true) {
        if ($f.ShowDialog($form) -ne 'OK') { return }
        $n = $tName.Text.Trim(); $err = @()
        if ($n -notmatch '^[a-z0-9][a-z0-9-]{1,30}$') { $err += 'Name: nur a-z, 0-9 und -, 2-31 Zeichen' }
        if ($tC.Text -notmatch '(?m)^services:') { $err += 'compose-Datei enthaelt keinen services:-Block' }
        foreach ($e in @($tE.Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^#' })) { if ($e -notmatch '^[A-Za-z_][A-Za-z0-9_]*=') { $err += "Variable ungueltig: $e" } }
        if ($err) { [System.Windows.Forms.MessageBox]::Show(($err -join "`n"), 'Eingabe pruefen') | Out-Null; continue }
        break
    }
    if ($tC.Text -match 'docker\.sock') { if (-not (Confirm-Action "Achtung: Der Stack bindet /var/run/docker.sock ein – das entspricht root-Rechten auf dem Server. Trotzdem installieren?")) { return } }
    if (-not (Confirm-Action "Stack '$n' auf $($script:Profile.Name) in $root/$n installieren und starten?")) { return }
    $bc = [Convert]::ToBase64String([System.Text.UTF8Encoding]::new($false).GetBytes($tC.Text.Replace("`r`n", "`n")))
    $be = [Convert]::ToBase64String([System.Text.UTF8Encoding]::new($false).GetBytes($tE.Text.Replace("`r`n", "`n") + "`n"))
    Start-Remote "Stack $n" (Get-RemoteScript 'NewStack' @{ N = $n; B64C = $bc; B64E = $be }) {
        $out.AppendText("`r`nNAECHSTER SCHRITT: im Nginx Proxy Manager einen Proxy Host auf den oben genannten Forward Hostname + Port anlegen (SSL, Force SSL, HTTP/2, keine Custom Location).`r`n")
        Update-ContainerList
    }
}
if (-not (Test-Cap 'docker')) { $combo.Enabled = $false }

# ---------------------------------------------------------------------------
# Tab: App-Katalog (Portainer-Templates, ~900 Apps)
# ---------------------------------------------------------------------------
$CatalogUrl  = 'https://raw.githubusercontent.com/Lissy93/portainer-templates/main/templates.json'
$CatalogFile = Join-Path $ToolDir 'catalog.json'
$script:Catalog = @(); $script:CatView = @(); $script:InstImages = @{}; $script:InstDirs = @{}

$catTab = [System.Windows.Forms.TabPage]@{ Text = 'App-Katalog'; Padding = [System.Windows.Forms.Padding]::new(6) }
[void]$tabs.TabPages.Add($catTab)
$catLayout = [System.Windows.Forms.TableLayoutPanel]@{ Dock = 'Fill'; ColumnCount = 2; RowCount = 2 }
[void]$catLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 55))
[void]$catLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 45))
[void]$catLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Absolute', 40))
[void]$catLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Percent', 100))
$catTab.Controls.Add($catLayout)

$catTop = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; WrapContents = $false }
$catLayout.Controls.Add($catTop, 0, 0); $catLayout.SetColumnSpan($catTop, 2)
$lblSearch = [System.Windows.Forms.Label]@{ Text = 'Suche:'; AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(3, 9, 0, 0) }
$txtCat = [System.Windows.Forms.TextBox]@{ Width = 220; Margin = [System.Windows.Forms.Padding]::new(3, 6, 3, 3) }
$cmbCat = [System.Windows.Forms.ComboBox]@{ Width = 200; DropDownStyle = 'DropDownList'; Margin = [System.Windows.Forms.Padding]::new(3, 6, 3, 3) }
$cmbKind = [System.Windows.Forms.ComboBox]@{ Width = 150; DropDownStyle = 'DropDownList'; Margin = [System.Windows.Forms.Padding]::new(3, 6, 3, 3) }
[void]$cmbKind.Items.AddRange(@('Alle Arten', 'Einzel-Container', 'Stacks (mehrteilig)', 'Installiert'))
$cmbKind.SelectedIndex = 0
$btnCatReload = [System.Windows.Forms.Button]@{ Text = 'Katalog aktualisieren'; Width = 160; Height = 28 }
$lblCatCount = [System.Windows.Forms.Label]@{ AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(8, 9, 0, 0); Text = '' }
$catTop.Controls.AddRange(@($lblSearch, $txtCat, $cmbCat, $cmbKind, $btnCatReload, $lblCatCount))

$lvCat = [System.Windows.Forms.ListView]@{ View = 'Details'; FullRowSelect = $true; MultiSelect = $false; Dock = 'Fill'; HideSelection = $false }
foreach ($c in @(@('App', 210), @('Kategorie', 170), @('Art', 80), @('Status', 90))) { [void]$lvCat.Columns.Add($c[0], $c[1]) }
$catLayout.Controls.Add($lvCat, 0, 1)

$catRight = [System.Windows.Forms.TableLayoutPanel]@{ Dock = 'Fill'; ColumnCount = 1; RowCount = 3 }
[void]$catRight.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Absolute', 72))
[void]$catRight.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Percent', 100))
[void]$catRight.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Absolute', 46))
$catLayout.Controls.Add($catRight, 1, 1)
$catHead = [System.Windows.Forms.Panel]@{ Dock = 'Fill' }
$picCat = [System.Windows.Forms.PictureBox]@{ Left = 2; Top = 2; Width = 64; Height = 64; SizeMode = 'Zoom' }
$lblCatTitle = [System.Windows.Forms.Label]@{ Left = 76; Top = 6; Width = 420; Height = 60; Font = [System.Drawing.Font]::new('Segoe UI', 12, [System.Drawing.FontStyle]::Bold); Text = 'App auswaehlen' }
$catHead.Controls.AddRange(@($picCat, $lblCatTitle))
$catRight.Controls.Add($catHead, 0, 0)
$txtCatDetail = [System.Windows.Forms.TextBox]@{ Dock = 'Fill'; Multiline = $true; ReadOnly = $true; ScrollBars = 'Vertical'; BackColor = [System.Drawing.SystemColors]::Window }
$catRight.Controls.Add($txtCatDetail, 0, 1)
$catBtns = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill' }
$btnCatInstall = [System.Windows.Forms.Button]@{ Text = 'Installieren…'; Width = 150; Height = 34; BackColor = [System.Drawing.Color]::FromArgb(255, 235, 230) }
$btnCatWeb = [System.Windows.Forms.Button]@{ Text = 'Projektseite'; Width = 120; Height = 34 }
$catBtns.Controls.AddRange(@($btnCatInstall, $btnCatWeb))
$catRight.Controls.Add($catBtns, 0, 2)
if (-not (Test-Cap 'docker', 'npm')) { $btnCatInstall.Enabled = $false; $script:tip.SetToolTip($catBtns, 'Installation braucht Docker + Nginx Proxy Manager auf diesem Server') }

function Remove-Html([string]$s) { if (-not $s) { return '' }; return (($s -replace '<br\s*/?>', "`n" -replace '</p>\s*<p>', "`n" -replace '<[^>]+>', '') -replace '&amp;', '&' -replace '&lt;', '<' -replace '&gt;', '>').Trim() }

function Get-ImageRepo([string]$img) {
    $r = $img -replace '@sha256:.*$', ''
    $last = $r.Split('/')[-1]; if ($last -match ':') { $r = $r.Substring(0, $r.LastIndexOf(':')) }
    $r = $r -replace '^docker\.io/', '' -replace '^library/', ''
    return $r.ToLower()
}

function Get-WebPort($Ports) {
    $tcp = @()
    foreach ($p in @($Ports)) {
        $s = [string]$p; if (-not $s -or $s -match '/udp$') { continue }
        $c = ($s -replace '/tcp$', '').Split(':')[-1]
        if ($c -match '^\d+$') { $tcp += [int]$c }
    }
    foreach ($pref in 80, 8080, 3000, 9443, 8096, 5000, 9000, 8000, 8081, 8888, 8443, 443) { if ($tcp -contains $pref) { return [string]$pref } }
    if ($tcp) { return [string]$tcp[0] }
    return ''
}

function Import-Catalog([switch]$Force) {
    $form.Cursor = 'WaitCursor'
    try {
        $fresh = (Test-Path $CatalogFile) -and ((Get-Item $CatalogFile).LastWriteTime -gt (Get-Date).AddDays(-7))
        if ($Force -or -not $fresh) {
            $lblCatCount.Text = 'Lade Katalog ...'; $form.Refresh()
            try { Invoke-WebRequest -Uri $CatalogUrl -OutFile "$CatalogFile.tmp" -TimeoutSec 60; Move-Item "$CatalogFile.tmp" $CatalogFile -Force }
            catch { if (-not (Test-Path $CatalogFile)) { [System.Windows.Forms.MessageBox]::Show("Katalog konnte nicht geladen werden:`n$($_.Exception.Message)") | Out-Null; return } }
        }
        $j = Get-Content $CatalogFile -Raw | ConvertFrom-Json
        $script:Catalog = @($j.templates | Where-Object { $_.type -in 1, 3 -and ($_.image -or $_.repository) } | ForEach-Object {
                $t = ($_.title -replace '\s*\((container|stack)\)\s*$', '').Trim()
                [pscustomobject]@{ Title = $t; Kind = $(if ($_.type -eq 1) { 'Container' } else { 'Stack' }); Cats = (@($_.categories) -join ', '); T = $_ }
            } | Sort-Object Title)
        $cats = @($script:Catalog | ForEach-Object { $_.T.categories } | Where-Object { $_ } | Sort-Object -Unique)
        $cmbCat.Items.Clear(); [void]$cmbCat.Items.Add('Alle Kategorien'); foreach ($c in $cats) { [void]$cmbCat.Items.Add($c) }; $cmbCat.SelectedIndex = 0
        # Was laeuft schon auf dem Server?
        $script:InstImages = @{}; $script:InstDirs = @{}
        if (Test-Cap 'docker') {
            foreach ($l in (Invoke-RemoteSync (Get-RemoteScript 'InstalledApps'))) {
                if ($l -like 'IMG|*') { $script:InstImages[(Get-ImageRepo $l.Substring(4))] = $true }
                elseif ($l -like 'DIR|*') { $script:InstDirs[$l.Substring(4)] = $true }
            }
        }
        Update-CatalogView
    } finally { $form.Cursor = 'Default' }
}

function Get-CatStatus($e) {
    if ($e.Kind -eq 'Container' -and $e.T.image -and $script:InstImages.ContainsKey((Get-ImageRepo $e.T.image))) { return 'installiert' }
    if ($e.Kind -eq 'Stack' -and $script:InstDirs.ContainsKey((ConvertTo-Slug ([string]$e.T.name)))) { return 'installiert?' }
    return ''
}

function Update-CatalogView {
    $q = $txtCat.Text.Trim(); $cat = [string]$cmbCat.SelectedItem; $kind = $cmbKind.SelectedIndex
    $script:CatView = @($script:Catalog | Where-Object {
            (-not $q -or $_.Title -like "*$q*" -or $_.T.description -like "*$q*" -or $_.T.image -like "*$q*") -and
            ($cat -eq 'Alle Kategorien' -or -not $cat -or @($_.T.categories) -contains $cat) -and
            ($kind -eq 0 -or ($kind -eq 1 -and $_.Kind -eq 'Container') -or ($kind -eq 2 -and $_.Kind -eq 'Stack') -or ($kind -eq 3 -and (Get-CatStatus $_)))
        })
    $lvCat.BeginUpdate(); $lvCat.Items.Clear()
    foreach ($e in $script:CatView) {
        $it = [System.Windows.Forms.ListViewItem]::new($e.Title)
        [void]$it.SubItems.Add($e.Cats); [void]$it.SubItems.Add($e.Kind)
        $st = Get-CatStatus $e; [void]$it.SubItems.Add($st)
        if ($st) { $it.ForeColor = [System.Drawing.Color]::DarkGreen }
        [void]$lvCat.Items.Add($it)
    }
    $lvCat.EndUpdate()
    $lblCatCount.Text = "$($script:CatView.Count) von $($script:Catalog.Count) Apps  |  Quelle: Portainer-Templates (Lissy93)  |  Stand: $((Get-Item $CatalogFile -ErrorAction SilentlyContinue).LastWriteTime.ToString('dd.MM.yyyy'))"
}

function Get-CatSelected { if ($lvCat.SelectedIndices.Count) { $script:CatView[$lvCat.SelectedIndices[0]] } else { $null } }

$lvCat.Add_SelectedIndexChanged({
    $e = Get-CatSelected; if (-not $e) { return }
    $t = $e.T
    $lblCatTitle.Text = "$($e.Title)`r`n" + $(if ($e.Kind -eq 'Stack') { 'Stack (mehrere Container)' } else { [string]$t.image })
    $picCat.Image = $null; if ($t.logo) { try { $picCat.LoadAsync([string]$t.logo) } catch {} }
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine((Remove-Html ([string]$t.description))).AppendLine()
    if ($t.categories) { [void]$sb.AppendLine("Kategorien: $(@($t.categories) -join ', ')") }
    if ($e.Kind -eq 'Container') {
        [void]$sb.AppendLine("Image: $($t.image)")
        if ($t.ports) { [void]$sb.AppendLine("Ports im Template: $(@($t.ports) -join ', ')   -> Web-Port: $(Get-WebPort $t.ports)") }
        if ($t.volumes) { [void]$sb.AppendLine("Volumes: $((@($t.volumes) | ForEach-Object { $_.container }) -join ', ')") }
        if ($t.privileged -or $t.network -eq 'host') { [void]$sb.AppendLine('!! Das Template verlangt Sonderrechte (privileged/host-Netz) – wird nicht automatisch uebernommen.') }
    } else {
        [void]$sb.AppendLine("Quelle: $($t.repository.url)  ->  $($t.repository.stackfile)")
    }
    if ($t.env) { [void]$sb.AppendLine("Variablen: $((@($t.env) | ForEach-Object { $_.name }) -join ', ')") }
    if ($t.note) { [void]$sb.AppendLine().AppendLine("Hinweis: $(Remove-Html ([string]$t.note))") }
    $st = Get-CatStatus $e; if ($st) { [void]$sb.AppendLine().AppendLine("Status auf $($script:Profile.Name): $st") }
    $txtCatDetail.Text = $sb.ToString().Replace("`n", "`r`n").Replace("`r`r", "`r")
})

$txtCat.Add_TextChanged({ Update-CatalogView })
$cmbCat.Add_SelectedIndexChanged({ if ($script:Catalog) { Update-CatalogView } })
$cmbKind.Add_SelectedIndexChanged({ if ($script:Catalog) { Update-CatalogView } })
$btnCatReload.Add_Click({ Import-Catalog -Force })
$btnCatWeb.Add_Click({
    $e = Get-CatSelected; if (-not $e) { return }
    $u = if ($e.Kind -eq 'Stack') { [string]$e.T.repository.url } elseif ($e.T.image -match '^ghcr\.io/') { "https://github.com/$((($e.T.image -replace '^ghcr\.io/', '') -split '[:@]')[0])" } else { "https://hub.docker.com/r/$(if ((Get-ImageRepo $e.T.image) -notmatch '/') { "library/$(Get-ImageRepo $e.T.image)" } else { Get-ImageRepo $e.T.image })" }
    if ($u -match '^https://') { Start-Process $u }
})
$lvCat.Add_DoubleClick({ $btnCatInstall.PerformClick() })

$btnCatInstall.Add_Click({
    $e = Get-CatSelected; if (-not $e) { [System.Windows.Forms.MessageBox]::Show('Bitte zuerst eine App auswaehlen.') | Out-Null; return }
    $t = $e.T
    $name = ConvertTo-Slug $(if ($t.name) { [string]$t.name } else { $e.Title })
    $envList = @(@($t.env) | Where-Object { $_.name } | ForEach-Object {
            $v = [string]$_.default
            if ($_.name -eq 'TZ') { $v = 'Europe/Berlin' }
            "$($_.name)=$v"
        })
    $note = Remove-Html ([string]$t.note)
    if ($e.Kind -eq 'Container') {
        $vols = @(@($t.volumes) | Where-Object { $_.container } | ForEach-Object {
                $c = ([string]$_.container).Trim(); $b = ([string]$_.bind).Trim()
                if ($b -in '/etc/localtime', '/etc/timezone', '/var/run/docker.sock') { "${b}:$c" } else { $c }
            })
        $other = @(@($t.ports) | Where-Object { $_ -and ((([string]$_ -replace '/(tcp|udp)$', '').Split(':')[-1]) -ne (Get-WebPort $t.ports) -or $_ -match '/udp$') })
        $info = "$($e.Title) – $(([string]$t.description).Split("`n")[0])"
        if ($info.Length -gt 220) { $info = $info.Substring(0, 220) + ' …' }
        if ($other) { $info += "`nWeitere Ports im Template (nicht uebernommen): $($other -join ', ')" }
        Show-NewServiceDialog @{ Title = $e.Title; Name = $name; Image = [string]$t.image; Port = (Get-WebPort $t.ports); Volumes = $vols; Env = $envList; Info = $info }
    } else {
        $repo = [string]$t.repository.url; $file = [string]$t.repository.stackfile
        if ($repo -notmatch '^https://github\.com/([^/]+)/([^/]+?)(\.git)?/?$') { [System.Windows.Forms.MessageBox]::Show("Nur GitHub-Stacks werden unterstuetzt:`n$repo") | Out-Null; return }
        $owner = $Matches[1]; $rp = $Matches[2]; $compose = $null
        $form.Cursor = 'WaitCursor'
        foreach ($br in 'main', 'master') {
            try { $compose = (Invoke-WebRequest -Uri "https://raw.githubusercontent.com/$owner/$rp/$br/$file" -TimeoutSec 20).Content; if ($compose) { break } } catch {}
        }
        $form.Cursor = 'Default'
        if (-not $compose) { [System.Windows.Forms.MessageBox]::Show("compose-Datei nicht gefunden:`n$repo -> $file") | Out-Null; return }
        if ($compose -is [byte[]]) { $compose = [System.Text.Encoding]::UTF8.GetString($compose) }
        Show-StackDialog $e.Title $name $compose $envList "$($e.Title): $(([string]$t.description).Split("`n")[0])`n$note"
    }
})

# ---------------------------------------------------------------------------
# Tab: Sicherheit
# ---------------------------------------------------------------------------
$p4 = New-Tab 'Sicherheit'
Add-Button $p4 'Offene Ports' { Start-Remote 'Offene Ports' (Get-RemoteScript 'Ports') } | Out-Null
Add-Button $p4 'Anmeldungen / SSH-Versuche' { Start-Remote 'Anmeldungen' (Get-RemoteScript 'Logins') } | Out-Null
Add-Button $p4 'Firewall ufw-Status' { Open-Terminal 'ufw-Status' "${S}ufw status verbose" } -Need 'ufw' | Out-Null
Add-Button $p4 'Meine oeffentliche IP' {
    try { $myIp = (Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 10) } catch { $myIp = "nicht ermittelbar: $($_.Exception.Message)" }
    $out.Clear(); $out.AppendText("Deine aktuelle oeffentliche IP: $myIp`r`n`r`nTipp: im Tab 'Sperren & Whitelist' auf die Whitelist setzen, damit du dich nicht aussperrst.`r`n")
} | Out-Null

# ---------------------------------------------------------------------------
# Tab: Sperren & Whitelist
# ---------------------------------------------------------------------------
$banTab = [System.Windows.Forms.TabPage]@{ Text = 'Sperren & Whitelist'; Padding = [System.Windows.Forms.Padding]::new(6) }
[void]$tabs.TabPages.Add($banTab)
$banLayout = [System.Windows.Forms.TableLayoutPanel]@{ Dock = 'Fill'; ColumnCount = 2; RowCount = 3 }
[void]$banLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 50))
[void]$banLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 50))
[void]$banLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Absolute', 40))
[void]$banLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Percent', 100))
[void]$banLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Absolute', 88))
$banTab.Controls.Add($banLayout)

$banTop = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; WrapContents = $false }
$banLayout.Controls.Add($banTop, 0, 0); $banLayout.SetColumnSpan($banTop, 2)
$btnBanRefresh = [System.Windows.Forms.Button]@{ Text = 'Aktualisieren'; Width = 130; Height = 30 }
$btnBanSetup   = [System.Windows.Forms.Button]@{ Text = 'Einrichtung (einmalig)'; Width = 180; Height = 30 }
$lblBanInfo    = [System.Windows.Forms.Label]@{ AutoSize = $true; Padding = [System.Windows.Forms.Padding]::new(8, 8, 0, 0); Text = 'Noch nicht geladen' }
$banTop.Controls.AddRange(@($btnBanRefresh, $btnBanSetup, $lblBanInfo))
if (-not (Test-Cap 'nft')) { $btnBanSetup.Enabled = $false; $script:tip.SetToolTip($btnBanSetup, 'nftables fehlt auf diesem Server') }

function New-Grid([string[]]$Columns) {
    $g = [System.Windows.Forms.DataGridView]@{
        Dock = 'Fill'; AllowUserToAddRows = $false; AllowUserToDeleteRows = $false; RowHeadersVisible = $false
        SelectionMode = 'FullRowSelect'; AutoSizeColumnsMode = 'Fill'; BackgroundColor = [System.Drawing.SystemColors]::Window
    }
    $chk = [System.Windows.Forms.DataGridViewCheckBoxColumn]@{ HeaderText = ''; Width = 30; AutoSizeMode = 'None'; Name = 'Sel' }
    [void]$g.Columns.Add($chk)
    foreach ($c in $Columns) { [void]$g.Columns.Add([System.Windows.Forms.DataGridViewTextBoxColumn]@{ HeaderText = $c; ReadOnly = $true; Name = $c }) }
    $g.Add_CellClick({ param($s, $e)
        if ($e.RowIndex -ge 0 -and $e.ColumnIndex -ne 0) {
            $cell = $s.Rows[$e.RowIndex].Cells[0]
            if (-not $cell.ReadOnly) { $cell.Value = -not [bool]$cell.Value }
        }
    })
    return $g
}

$grpBans = [System.Windows.Forms.GroupBox]@{ Text = 'Gesperrte IPs'; Dock = 'Fill' }
$gridBans = New-Grid @('Quelle', 'Block', 'IP / Netz', 'Info')
$gridBans.Columns['Quelle'].FillWeight = 22; $gridBans.Columns['Block'].FillWeight = 30; $gridBans.Columns['IP / Netz'].FillWeight = 30; $gridBans.Columns['Info'].FillWeight = 34
$grpBans.Controls.Add($gridBans)
$banLayout.Controls.Add($grpBans, 0, 1)

$grpWl = [System.Windows.Forms.GroupBox]@{ Text = 'Whitelist (wird nie gesperrt)'; Dock = 'Fill' }
$gridWl = New-Grid @('Gilt fuer', 'IP / Netz', 'Art')
$gridWl.Columns['Gilt fuer'].FillWeight = 30; $gridWl.Columns['IP / Netz'].FillWeight = 40; $gridWl.Columns['Art'].FillWeight = 30
$grpWl.Controls.Add($gridWl)
$banLayout.Controls.Add($grpWl, 1, 1)

$banBottom = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; WrapContents = $true }
$btnUnban   = [System.Windows.Forms.Button]@{ Text = 'Markierte freigeben'; Width = 160; Height = 34 }
$btnUnbanWl = [System.Windows.Forms.Button]@{ Text = 'Freigeben + whitelisten'; Width = 180; Height = 34 }
$btnPermSel = [System.Windows.Forms.Button]@{ Text = 'Markierte permanent sperren'; Width = 210; Height = 34 }
$btnUnban.BackColor = $btnUnbanWl.BackColor = $btnPermSel.BackColor = [System.Drawing.Color]::FromArgb(255, 235, 230)
$txtPerm    = [System.Windows.Forms.TextBox]@{ Width = 200; Margin = [System.Windows.Forms.Padding]::new(3, 9, 3, 3) }
$btnPermAdd = [System.Windows.Forms.Button]@{ Text = 'Permanent sperren'; Width = 150; Height = 34; BackColor = [System.Drawing.Color]::FromArgb(255, 235, 230) }
$lblPerm    = [System.Windows.Forms.Label]@{ Text = 'IP / Netz / Wildcard:'; AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(3, 12, 0, 3) }
$banBottom.Controls.AddRange(@($btnUnban, $btnUnbanWl, $btnPermSel, $lblPerm, $txtPerm, $btnPermAdd))
$banBottom.SetFlowBreak($btnPermSel, $true)
$script:tip.SetToolTip($txtPerm, "z. B. 45.148.10.121  oder  45.148.10.*  oder  45.148.*.*  oder  45.148.0.0/16`nGesperrt wird fuer ALLE Dienste, dauerhaft.")
$script:tip.SetToolTip($btnPermSel, 'Sperrt die markierten IPs dauerhaft fuer alle Dienste')
$banLayout.Controls.Add($banBottom, 0, 2)

$wlBottom = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; WrapContents = $false }
$txtWl  = [System.Windows.Forms.TextBox]@{ Width = 130; Margin = [System.Windows.Forms.Padding]::new(3, 9, 3, 3) }
$cmbWl  = [System.Windows.Forms.ComboBox]@{ Width = 100; DropDownStyle = 'DropDownList'; Margin = [System.Windows.Forms.Padding]::new(3, 9, 3, 3) }
$wlOptions = @()
if ((Test-Cap 'fail2ban') -and (Test-Cap 'mailcow')) { $wlOptions += @{ Text = 'SSH + Mail'; T = @('fail2ban', 'mailcow') } }
if (Test-Cap 'fail2ban') { $wlOptions += @{ Text = 'nur SSH'; T = @('fail2ban') } }
if (Test-Cap 'mailcow') { $wlOptions += @{ Text = 'nur Mail'; T = @('mailcow') } }
foreach ($o in $wlOptions) { [void]$cmbWl.Items.Add($o.Text) }
if ($cmbWl.Items.Count) { $cmbWl.SelectedIndex = 0 }
$btnWlAdd  = [System.Windows.Forms.Button]@{ Text = 'Hinzufuegen'; Width = 92; Height = 34 }
$btnWlMine = [System.Windows.Forms.Button]@{ Text = 'Meine IP'; Width = 72; Height = 34 }
$btnWlDel  = [System.Windows.Forms.Button]@{ Text = 'Markierte entfernen'; Width = 140; Height = 34; BackColor = [System.Drawing.Color]::FromArgb(255, 235, 230) }
$wlBottom.Controls.AddRange(@($txtWl, $cmbWl, $btnWlAdd, $btnWlMine, $btnWlDel))
$banLayout.Controls.Add($wlBottom, 1, 2)
$script:tip.SetToolTip($txtWl, 'IP oder Netz, z. B. 198.51.100.7 oder 198.51.100.0/24')
$script:tip.SetToolTip($btnWlMine, 'Deine aktuelle oeffentliche IP eintragen')
if (-not $wlOptions) { $txtWl.Enabled = $cmbWl.Enabled = $btnWlAdd.Enabled = $btnWlMine.Enabled = $false; $script:tip.SetToolTip($wlBottom, 'Weder fail2ban noch Mailcow auf diesem Server') }

$script:SudoOk = $false; $script:PermOk = $false

function Test-IpOrNet([string]$s) {
    if ($s -notmatch '^[0-9a-fA-F:.]+(/\d{1,3})?$') { return $false }
    $addr = $null
    return [System.Net.IPAddress]::TryParse($s.Split('/')[0], [ref]$addr)
}

function Update-BanView {
    $form.Cursor = 'WaitCursor'; $lblBanInfo.Text = 'Lade ...'; $form.Refresh()
    try { $lines = Invoke-RemoteSync (Get-RemoteScript 'BanList') } finally { $form.Cursor = 'Default' }
    $gridBans.Rows.Clear(); $gridWl.Rows.Clear()
    $script:SudoOk = $false; $script:PermOk = $false; $f2bState = 'ok'
    $jails = @(); $wlRuntime = @{}; $wlFile = @(); $bans = 0; $mcWl = @()
    foreach ($l in $lines) {
        $p = "$l".Split('|')
        switch ($p[0]) {
            'INFO' { switch ($p[1]) { 'sudo-ok' { $script:SudoOk = $true } 'perm-ok' { $script:PermOk = $true } 'nosudo' { $f2bState = 'nosudo' } 'nof2b' { $f2bState = 'none' } } }
            'JAIL' { $jails += $p[1] }
            'BAN' {
                $src = switch ($p[1]) { 'fail2ban' { 'fail2ban (Server)' } 'perm' { 'PERMANENT' } default { 'Mailcow (Mail)' } }
                $block = switch ($p[2]) { 'netfilter' { 'Mail-Logins (automatisch)' } 'denylist' { 'Mailcow-Denylist' } 'blocklist' { 'Sperrliste (alle Dienste)' } default { "Jail: $($p[2])" } }
                $info = if ($p[4] -eq 'perm') { 'dauerhaft' }
                        elseif ($p[4] -match '^\d+$') {
                            $until = [DateTimeOffset]::FromUnixTimeSeconds([long]$p[4]).ToLocalTime()
                            $left = [int][Math]::Ceiling(($until - [DateTimeOffset]::Now).TotalMinutes)
                            $leftTxt = if ($left -ge 120) { "noch $([Math]::Round($left / 60, 1)) h" } elseif ($left -gt 0) { "noch $left min" } else { 'laeuft ab' }
                            "bis $($until.ToString('dd.MM. HH:mm'))  ($leftTxt)"
                        } else { $p[4] }
                $i = $gridBans.Rows.Add($false, $src, $block, $p[3], $info)
                $gridBans.Rows[$i].Tag = @{ Src = $p[1]; Jail = $p[2]; Ip = $p[3] }
                if ($p[1] -eq 'perm') { $gridBans.Rows[$i].DefaultCellStyle.ForeColor = [System.Drawing.Color]::DarkRed }
                $bans++
            }
            'WLJ' { if (-not $wlRuntime.ContainsKey($p[2])) { $wlRuntime[$p[2]] = @() }; $wlRuntime[$p[2]] += $p[1] }
            'WLFILE' { $wlFile += $p[1] }
            'WL' { $mcWl += $p[2] }
        }
    }
    foreach ($e in (@($wlRuntime.Keys) + $wlFile | Select-Object -Unique)) {
        $editable = $wlFile -contains $e
        $art = if (-not $editable) { 'System (fest)' } elseif ($script:SudoOk -and -not $wlRuntime.ContainsKey($e)) { 'eigene (noch nicht aktiv)' } else { 'eigene' }
        $i = $gridWl.Rows.Add($false, 'SSH (fail2ban)', $e, $art)
        $gridWl.Rows[$i].Tag = @{ Src = 'fail2ban'; Ip = $e }
        if (-not $editable) { $gridWl.Rows[$i].Cells[0].ReadOnly = $true; $gridWl.Rows[$i].DefaultCellStyle.ForeColor = [System.Drawing.Color]::Gray }
    }
    foreach ($e in $mcWl) {
        $i = $gridWl.Rows.Add($false, 'Mail (Mailcow)', $e, 'eigene')
        $gridWl.Rows[$i].Tag = @{ Src = 'mailcow'; Ip = $e }
    }
    $f2bText = switch ($f2bState) { 'none' { 'fail2ban: nicht installiert' } 'nosudo' { 'fail2ban: KEIN ZUGRIFF (sudo)' } default { "fail2ban-Jails: $($jails -join ', ')" } }
    $permText = if ($script:PermOk) { 'Sperrliste aktiv' } elseif (Test-Cap 'nft') { 'Sperrliste nicht eingerichtet' } else { 'Sperrliste nicht moeglich (kein nftables)' }
    $hint = if (($f2bState -eq 'nosudo') -or (-not $script:PermOk -and (Test-Cap 'nft'))) { '  ->  "Einrichtung (einmalig)" ausfuehren' } else { '' }
    $lblBanInfo.Text = "$bans Sperre(n)  |  $f2bText  |  $permText  |  Stand $(Get-Date -Format 'HH:mm:ss')$hint"
    $lblBanInfo.ForeColor = if ($hint) { [System.Drawing.Color]::DarkRed } else { [System.Drawing.SystemColors]::ControlText }
}

function Invoke-BanActions([string[]]$Actions, [string]$Title) {
    if (-not $Actions) { return }
    $b64 = [Convert]::ToBase64String([System.Text.UTF8Encoding]::new($false).GetBytes(($Actions -join "`n") + "`n"))
    $form.Cursor = 'WaitCursor'
    try { $res = Invoke-RemoteSync (Get-RemoteScript 'BanAction' @{ B64 = $b64 }) } finally { $form.Cursor = 'Default' }
    $out.Clear(); $out.AppendText("### $Title   [$($script:Profile.Name)]   ($(Get-Date -Format 'HH:mm:ss'))`r`n`r`n" + ($res -join "`r`n") + "`r`n")
    Start-Sleep -Seconds 2
    Update-BanView
}

function Get-CheckedTags($Grid) {
    $Grid.EndEdit()
    return @($Grid.Rows | Where-Object { [bool]$_.Cells[0].Value -and -not $_.Cells[0].ReadOnly } | ForEach-Object { $_.Tag })
}

function Get-WlTargets { if ($cmbWl.SelectedIndex -ge 0) { $wlOptions[$cmbWl.SelectedIndex].T } else { @() } }
function Get-AllWlTargets { @(@('fail2ban', 'mailcow') | Where-Object { Test-Cap $_ }) }

function Convert-ToBlockEntry([string]$s) {
    $s = $s.Trim()
    if ($s -match '^(\d{1,3}|\*)(\.(\d{1,3}|\*)){3}$') {
        $oct = $s.Split('.'); $fixed = 0; $seenStar = $false
        foreach ($o in $oct) {
            if ($o -eq '*') { $seenStar = $true }
            elseif ($seenStar) { return $null }
            elseif ([int]$o -gt 255) { return $null }
            else { $fixed++ }
        }
        if (-not $seenStar) { return $s }
        if ($fixed -eq 0) { return $null }
        $net = ($oct | ForEach-Object { if ($_ -eq '*') { '0' } else { $_ } }) -join '.'
        return "$net/$($fixed * 8)"
    }
    if (Test-IpOrNet $s) { return $s }
    return $null
}

function Test-F2bNeeded([string[]]$Actions) {
    if (-not $script:PermOk -and -not (Test-Cap 'permlist') -and ($Actions | Where-Object { $_ -like '*|perm|*' })) {
        [System.Windows.Forms.MessageBox]::Show('Die permanente Sperrliste ist auf diesem Server noch nicht eingerichtet. Bitte zuerst "Einrichtung (einmalig)" ausfuehren und danach "Aktualisieren".') | Out-Null
        return $false
    }
    if (-not $script:SudoOk -and ($Actions | Where-Object { $_ -like '*|fail2ban|*' })) {
        [System.Windows.Forms.MessageBox]::Show('Auf fail2ban besteht kein Zugriff (sudo). Bitte zuerst "Einrichtung (einmalig)" ausfuehren und danach "Aktualisieren".') | Out-Null
        return $false
    }
    return $true
}

$btnBanRefresh.Add_Click({ Update-BanView })
function Invoke-Setup {
    if (-not (Confirm-Action "Auf $($script:Profile.Name) wird eingerichtet bzw. aktualisiert:`n- /etc/serveradmin/: permanente Sperrliste (nftables, gilt fuer alle Dienste)`n- Dienst serveradmin-blocklist: laedt die Sperrliste bei jedem Start`n- Auto-Sperre: Log-Auswertung alle 10 Minuten (bleibt AUS, bis du sie einschaltest)`n- /etc/sudoers.d/serveradmin: ServerAdmin darf ohne Passwort genau die noetigen Befehle (nicht bei root)`n`nBestehende Sperren und Einstellungen bleiben erhalten.`nIm Terminal gibst du ggf. einmal dein sudo-Passwort ein. Fortfahren?")) { return }
    $setup = $SetupScript.Replace("`r`n", "`n").Replace('__COLLECTB64__', $CollectB64).Replace('__PYB64__', $AttacksB64).Replace('__AUTOBANB64__', $AutobanB64)
    # Skript zuerst hochladen (zu gross fuer eine Befehlszeile), dann im Terminal mit sudo ausfuehren
    $r = Invoke-RemoteSync ("umask 077; echo '" + (ConvertTo-B64 $setup) + "' | base64 -d > ~/.serveradmin-setup.sh && echo HOCHGELADEN")
    if (-not ($r -contains 'HOCHGELADEN')) { [System.Windows.Forms.MessageBox]::Show("Einrichtungsskript konnte nicht uebertragen werden:`n$($r -join "`n")") | Out-Null; return }
    Open-Terminal 'Einrichtung Sperren + Auto-Sperre' "${S}bash ~/.serveradmin-setup.sh; rm -f ~/.serveradmin-setup.sh"
}
$btnBanSetup.Add_Click({ Invoke-Setup })
$btnUnban.Add_Click({
    $sel = Get-CheckedTags $gridBans
    if (-not $sel) { [System.Windows.Forms.MessageBox]::Show('Bitte zuerst IPs ankreuzen.') | Out-Null; return }
    $acts = @($sel | ForEach-Object { if ($_.Src -eq 'perm') { "permdel|perm|-|$($_.Ip)" } else { "unban|$($_.Src)|$($_.Jail)|$($_.Ip)" } })
    if (-not (Test-F2bNeeded $acts)) { return }
    if (Confirm-Action "$($sel.Count) Sperre(n) auf $($script:Profile.Name) aufheben?`n`n$(($sel | ForEach-Object { $_.Ip }) -join "`n")") { Invoke-BanActions $acts 'Sperren aufheben' }
})
$btnUnbanWl.Add_Click({
    $sel = Get-CheckedTags $gridBans
    if (-not $sel) { [System.Windows.Forms.MessageBox]::Show('Bitte zuerst IPs ankreuzen.') | Out-Null; return }
    $acts = @(); $ips = @($sel | ForEach-Object { $_.Ip -replace '/(32|128)$', '' } | Select-Object -Unique)
    foreach ($s in $sel) { $acts += if ($s.Src -eq 'perm') { "permdel|perm|-|$($s.Ip)" } else { "unban|$($s.Src)|$($s.Jail)|$($s.Ip)" } }
    foreach ($ip in $ips) { foreach ($t in (Get-AllWlTargets)) { $acts += "wladd|$t|-|$ip" } }
    if (-not (Test-F2bNeeded $acts)) { return }
    if (Confirm-Action "Freigeben und dauerhaft whitelisten?`n`n$($ips -join "`n")") { Invoke-BanActions $acts 'Freigeben + whitelisten' }
})
$btnPermSel.Add_Click({
    $sel = @(Get-CheckedTags $gridBans | Where-Object { $_.Src -ne 'perm' })
    if (-not $sel) { [System.Windows.Forms.MessageBox]::Show('Bitte zuerst IPs ankreuzen (bereits permanente Eintraege werden uebersprungen).') | Out-Null; return }
    $ips = @($sel | ForEach-Object { $_.Ip -replace '/(32|128)$', '' } | Select-Object -Unique)
    $acts = @($ips | ForEach-Object { "permadd|perm|-|$_" })
    if (-not (Test-F2bNeeded $acts)) { return }
    if (Confirm-Action "Diese IPs auf $($script:Profile.Name) DAUERHAFT fuer alle Dienste sperren?`n`n$($ips -join "`n")") { Invoke-BanActions $acts 'Permanent sperren' }
})
$btnPermAdd.Add_Click({
    $raw = $txtPerm.Text.Trim()
    $entry = Convert-ToBlockEntry $raw
    if (-not $entry) { [System.Windows.Forms.MessageBox]::Show("Ungueltige Eingabe: '$raw'`n`nErlaubt sind z. B.:`n45.148.10.121`n45.148.10.*   (= 45.148.10.0/24)`n45.148.*.*    (= 45.148.0.0/16)`n45.*.*.*      (= 45.0.0.0/8)`n45.148.0.0/16") | Out-Null; return }
    $acts = @("permadd|perm|-|$entry")
    if (-not (Test-F2bNeeded $acts)) { return }
    $size = if ($entry -match '/(\d+)$' -and $entry -notmatch ':') { ' (' + ([Math]::Pow(2, 32 - [int]$Matches[1])).ToString('N0') + ' Adressen)' } else { '' }
    if (Confirm-Action "$raw  ->  $entry$size`n`nAuf $($script:Profile.Name) DAUERHAFT fuer alle Dienste sperren?`n`nDeine eigene IP, Whitelist-Eintraege und interne Netze sind automatisch geschuetzt.") {
        Invoke-BanActions $acts "Permanent sperren: $entry"; $txtPerm.Clear()
    }
})
$btnWlAdd.Add_Click({
    $ip = $txtWl.Text.Trim()
    if (-not (Test-IpOrNet $ip)) { [System.Windows.Forms.MessageBox]::Show('Bitte eine gueltige IP oder ein Netz eingeben, z. B. 198.51.100.7 oder 198.51.100.0/24.') | Out-Null; return }
    $acts = @(Get-WlTargets | ForEach-Object { "wladd|$_|-|$ip" })
    if (-not (Test-F2bNeeded $acts)) { return }
    Invoke-BanActions $acts "Whitelist: $ip hinzufuegen"
    $txtWl.Clear()
})
$btnWlMine.Add_Click({
    try { $txtWl.Text = (Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 10).Trim() } catch { [System.Windows.Forms.MessageBox]::Show("Oeffentliche IP nicht ermittelbar: $($_.Exception.Message)") | Out-Null }
})
$btnWlDel.Add_Click({
    $sel = Get-CheckedTags $gridWl
    if (-not $sel) { [System.Windows.Forms.MessageBox]::Show('Bitte zuerst Eintraege ankreuzen (Systemeintraege koennen nicht entfernt werden).') | Out-Null; return }
    $acts = @($sel | ForEach-Object { "wldel|$($_.Src)|-|$($_.Ip)" })
    if (-not (Test-F2bNeeded $acts)) { return }
    if (Confirm-Action "$($sel.Count) Eintrag/Eintraege von der Whitelist entfernen?`n`n$(($sel | ForEach-Object { "$($_.Ip)  ($($_.Src))" }) -join "`n")") { Invoke-BanActions $acts 'Whitelist: entfernen' }
})


# ---------------------------------------------------------------------------
# Tab: Angriffe (Log-Analyse, permanente Sperre, Auto-Sperre)
# ---------------------------------------------------------------------------
$atkTab = [System.Windows.Forms.TabPage]@{ Text = 'Angriffe'; Padding = [System.Windows.Forms.Padding]::new(6) }
[void]$tabs.TabPages.Add($atkTab)
$atkLayout = [System.Windows.Forms.TableLayoutPanel]@{ Dock = 'Fill'; ColumnCount = 2; RowCount = 3 }
[void]$atkLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 74))
[void]$atkLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 26))
[void]$atkLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Absolute', 42))
[void]$atkLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Percent', 100))
[void]$atkLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Absolute', 86))
$atkTab.Controls.Add($atkLayout)

# --- Kopfzeile: Zeitraum, Quellen, Filter ---
$atkTop = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; WrapContents = $false }
$atkLayout.Controls.Add($atkTop, 0, 0); $atkLayout.SetColumnSpan($atkTop, 2)
function New-Lbl([string]$t) { [System.Windows.Forms.Label]@{ Text = $t; AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(6, 11, 0, 0) } }
$AtkRanges = [ordered]@{ '1 Stunde' = 1; '6 Stunden' = 6; '24 Stunden' = 24; '3 Tage' = 72; '7 Tage' = 168; '30 Tage' = 720 }
$cmbAtkRange = [System.Windows.Forms.ComboBox]@{ Width = 100; DropDownStyle = 'DropDownList'; Margin = [System.Windows.Forms.Padding]::new(3, 8, 3, 3) }
foreach ($k in $AtkRanges.Keys) { [void]$cmbAtkRange.Items.Add($k) }; $cmbAtkRange.SelectedItem = '24 Stunden'
$chkSsh  = [System.Windows.Forms.CheckBox]@{ Text = 'SSH'; Checked = $true; AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(10, 10, 0, 0) }
$chkSmtp = [System.Windows.Forms.CheckBox]@{ Text = 'Mail-Versand (SMTP)'; Checked = $true; AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(6, 10, 0, 0) }
$chkImap = [System.Windows.Forms.CheckBox]@{ Text = 'Postfach (IMAP/POP)'; Checked = $true; AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(6, 10, 0, 0) }
$chkWeb  = [System.Windows.Forms.CheckBox]@{ Text = 'Web (Scanner/401/403)'; Checked = $true; AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(6, 10, 0, 0) }
$numAtkMin = [System.Windows.Forms.NumericUpDown]@{ Minimum = 1; Maximum = 100000; Value = 5; Width = 70; Margin = [System.Windows.Forms.Padding]::new(3, 8, 3, 3) }
$btnAtkScan = [System.Windows.Forms.Button]@{ Text = 'Analysieren'; Width = 120; Height = 30; Font = [System.Drawing.Font]::new('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold) }
$lblAtkInfo = [System.Windows.Forms.Label]@{ AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(8, 11, 0, 0); Text = 'Zeitraum und Quellen waehlen, dann "Analysieren".' }
$atkTop.Controls.AddRange(@((New-Lbl 'Zeitraum:'), $cmbAtkRange, $chkSsh, $chkSmtp, $chkImap, $chkWeb, (New-Lbl 'ab Versuchen:'), $numAtkMin, $btnAtkScan, $lblAtkInfo))
if (-not (Test-Cap 'mailcow|postfix')) { $chkSmtp.Checked = $chkSmtp.Enabled = $false; $chkImap.Checked = $chkImap.Enabled = $false }
if (-not (Test-Cap 'npm')) { $chkWeb.Checked = $chkWeb.Enabled = $false }
$script:tip.SetToolTip($chkWeb, 'Zugriffe auf typische Angriffsziele (wp-login.php, .env, phpmyadmin ...) und abgewiesene Logins (401/403) im Nginx Proxy Manager')

# --- Ergebnisliste ---
$gridAtk = New-Grid @('IP', 'Summe', 'SSH', 'SMTP', 'IMAP', 'Web', 'Zuerst', 'Zuletzt', 'Netz', 'IPs im Netz', 'Summe im Netz', 'Benutzer / Ziel', 'Status')
foreach ($c in 'Summe', 'SSH', 'SMTP', 'IMAP', 'Web', 'IPs im Netz', 'Summe im Netz') { $gridAtk.Columns[$c].ValueType = [int]; $gridAtk.Columns[$c].DefaultCellStyle.Alignment = 'MiddleRight' }
foreach ($c in 'Zuerst', 'Zuletzt') { $gridAtk.Columns[$c].ValueType = [datetime]; $gridAtk.Columns[$c].DefaultCellStyle.Format = 'dd.MM. HH:mm' }
$w = @{ IP = 120; Summe = 55; SSH = 45; SMTP = 50; IMAP = 50; Web = 45; Zuerst = 80; Zuletzt = 80; Netz = 115; 'IPs im Netz' = 50; 'Summe im Netz' = 60; 'Benutzer / Ziel' = 170; Status = 85 }
foreach ($k in $w.Keys) { $gridAtk.Columns[$k].FillWeight = $w[$k] }
$grpAtk = [System.Windows.Forms.GroupBox]@{ Text = 'Fehlversuche pro IP (Spaltenkopf anklicken zum Sortieren)'; Dock = 'Fill' }
$grpAtk.Controls.Add($gridAtk)
$atkLayout.Controls.Add($grpAtk, 0, 1)

# --- Aktionen unten ---
$atkBottom = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; WrapContents = $true }
$btnAtkPerm = [System.Windows.Forms.Button]@{ Text = 'Markierte permanent sperren'; Width = 210; Height = 34; BackColor = [System.Drawing.Color]::FromArgb(255, 235, 230) }
$btnAtkNet = [System.Windows.Forms.Button]@{ Text = 'Markierte als Netz sperren'; Width = 200; Height = 34; BackColor = [System.Drawing.Color]::FromArgb(255, 235, 230) }
$btnAtkMark = [System.Windows.Forms.Button]@{ Text = 'Alle ab Mindestzahl markieren'; Width = 210; Height = 34 }
$txtAtkWild = [System.Windows.Forms.TextBox]@{ Width = 150; Margin = [System.Windows.Forms.Padding]::new(14, 9, 3, 3) }
$btnAtkWild = [System.Windows.Forms.Button]@{ Text = 'Permanent sperren'; Width = 140; Height = 34; BackColor = [System.Drawing.Color]::FromArgb(255, 235, 230) }
$numNetIps = [System.Windows.Forms.NumericUpDown]@{ Minimum = 0; Maximum = 256; Value = 2; Width = 60; Margin = [System.Windows.Forms.Padding]::new(3, 9, 3, 3) }
$numNetSum = [System.Windows.Forms.NumericUpDown]@{ Minimum = 0; Maximum = 1000000; Value = 50; Width = 75; Margin = [System.Windows.Forms.Padding]::new(3, 9, 3, 3) }
$btnNetMark = [System.Windows.Forms.Button]@{ Text = 'Netze markieren'; Width = 140; Height = 34 }
$atkBottom.Controls.AddRange(@($btnAtkPerm, $btnAtkNet, $btnAtkMark, (New-Lbl 'IP/Netz/Wildcard:'), $txtAtkWild, $btnAtkWild,
        (New-Lbl 'Netze mit mind.'), $numNetIps, (New-Lbl 'IPs  UND  mind.'), $numNetSum, (New-Lbl 'Versuchen im Netz:'), $btnNetMark))
$atkBottom.SetFlowBreak($btnAtkWild, $true)
$script:tip.SetToolTip($btnNetMark, "Markiert alle IPs aus Netzen (/24), die beide Grenzen erreichen (0 = egal).`nDanach mit 'Markierte als Netz sperren' das ganze Netz sperren.")
$script:tip.SetToolTip($btnAtkNet, 'Sperrt das ganze Netz der markierten IPs (IPv4: /24 = 256 Adressen)')
$script:tip.SetToolTip($btnAtkMark, 'Markiert alle IPs mit mindestens so vielen Versuchen, ausser Whitelist / erfolgreiche Logins / geschuetzt / schon gesperrt')
$script:tip.SetToolTip($txtAtkWild, 'z. B. 45.148.10.*  oder  45.148.*.*  oder  45.148.0.0/16')
$atkLayout.Controls.Add($atkBottom, 0, 2)

# --- Auto-Sperre rechts ---
$grpAuto = [System.Windows.Forms.GroupBox]@{ Text = 'Auto-Sperre'; Dock = 'Fill' }
$atkLayout.Controls.Add($grpAuto, 1, 1); $atkLayout.SetRowSpan($grpAuto, 2)
$autoPanel = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; FlowDirection = 'TopDown'; WrapContents = $false; AutoScroll = $true }
$grpAuto.Controls.Add($autoPanel)
$chkAuto = [System.Windows.Forms.CheckBox]@{ Text = 'Auto-Sperre aktiv'; AutoSize = $true; Font = [System.Drawing.Font]::new('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold) }
# Grenze JE Quelle (0 = diese Quelle loest nicht aus). Eine IP wird gesperrt, sobald eine Quelle ihre Grenze erreicht.
function New-AutoRow([string]$Label, $Num) {
    $r = [System.Windows.Forms.FlowLayoutPanel]@{ FlowDirection = 'LeftToRight'; WrapContents = $false; AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(0) }
    $l = [System.Windows.Forms.Label]@{ Text = $Label; AutoSize = $false; Width = 150; Height = 22; TextAlign = 'MiddleLeft'; Margin = [System.Windows.Forms.Padding]::new(3, 4, 0, 0) }
    $r.Controls.AddRange(@($l, $Num)); return $r
}
$numASsh  = [System.Windows.Forms.NumericUpDown]@{ Minimum = 0; Maximum = 100000; Value = 10; Width = 70 }
$numASmtp = [System.Windows.Forms.NumericUpDown]@{ Minimum = 0; Maximum = 100000; Value = 20; Width = 70 }
$numAImap = [System.Windows.Forms.NumericUpDown]@{ Minimum = 0; Maximum = 100000; Value = 20; Width = 70 }
$numAWeb  = [System.Windows.Forms.NumericUpDown]@{ Minimum = 0; Maximum = 100000; Value = 0; Width = 70 }
$cmbAutoW = [System.Windows.Forms.ComboBox]@{ Width = 110; DropDownStyle = 'DropDownList' }
foreach ($k in @('1 Stunde', '6 Stunden', '24 Stunden', '3 Tage', '7 Tage')) { [void]$cmbAutoW.Items.Add($k) }; $cmbAutoW.SelectedItem = '24 Stunden'
$numAutoN = [System.Windows.Forms.NumericUpDown]@{ Minimum = 0; Maximum = 256; Value = 0; Width = 70 }
$numAutoM = [System.Windows.Forms.NumericUpDown]@{ Minimum = 0; Maximum = 1000000; Value = 0; Width = 70 }
$btnAutoSave = [System.Windows.Forms.Button]@{ Text = 'Speichern'; Width = 190; Height = 32; BackColor = [System.Drawing.Color]::FromArgb(255, 235, 230) }
$btnAutoRun  = [System.Windows.Forms.Button]@{ Text = 'Jetzt ausfuehren'; Width = 190; Height = 30 }
$btnAutoLog  = [System.Windows.Forms.Button]@{ Text = 'Protokoll anzeigen'; Width = 190; Height = 30 }
$btnAutoSetup = [System.Windows.Forms.Button]@{ Text = 'Einrichtung / Update'; Width = 190; Height = 30 }
$lblAuto = [System.Windows.Forms.Label]@{ Width = 210; Height = 110; Text = 'Status wird geladen ...' }
$autoPanel.Controls.AddRange(@($chkAuto,
        (New-Lbl 'Sperren ab Fehlversuchen je Quelle (0 = diese Quelle aus):'),
        (New-AutoRow 'SSH' $numASsh), (New-AutoRow 'Mail-Versand (SMTP)' $numASmtp),
        (New-AutoRow 'Postfach (IMAP/POP)' $numAImap), (New-AutoRow 'Web (vorsichtig!)' $numAWeb),
        (New-Lbl 'innerhalb von:'), $cmbAutoW,
        (New-Lbl '/24-Netz sperren ab IPs im Netz (0 = egal):'), $numAutoN,
        (New-Lbl 'und ab Versuchen im Netz (0 = egal):'), $numAutoM, (New-Lbl '(beide 0 = keine Netzsperren)'),
        $btnAutoSave, $btnAutoRun, $btnAutoLog, $btnAutoSetup, $lblAuto))
$script:tip.SetToolTip($chkAuto, "Prueft alle 10 Minuten die Logs und sperrt IPs dauerhaft.`nEine IP wird gesperrt, sobald IRGENDEINE Quelle ihre eigene Grenze erreicht.`nNie gesperrt werden: Whitelist, IPs mit erfolgreichem Login, interne Netze, Server-IPs.")
$script:tip.SetToolTip($numAWeb, 'Web-Treffer enthalten viele Scanner, aber auch Fehlbedienungen. Hohe Grenze verwenden (z. B. 100) oder 0 = aus.')
if (-not (Test-Cap 'nft')) { $grpAuto.Enabled = $false; $grpAuto.Text = 'Auto-Sperre (nicht moeglich: kein nftables)' }

$script:AtkAutoMap = @{ 1 = '1 Stunde'; 6 = '6 Stunden'; 24 = '24 Stunden'; 72 = '3 Tage'; 168 = '7 Tage' }
$script:AutobanLoaded = $false; $script:AutobanInstalled = $false

function Get-AtkSources { @(@{ C = $chkSsh; N = 'ssh' }, @{ C = $chkSmtp; N = 'smtp' }, @{ C = $chkImap; N = 'imap' }, @{ C = $chkWeb; N = 'web' } | Where-Object { $_.C.Checked } | ForEach-Object { $_.N }) }

function Invoke-AttackScan {
    $srcs = Get-AtkSources
    if (-not $srcs) { [System.Windows.Forms.MessageBox]::Show('Bitte mindestens eine Quelle auswaehlen.') | Out-Null; return }
    $h = $AtkRanges[[string]$cmbAtkRange.SelectedItem]
    $lblAtkInfo.Text = "Analysiere $($cmbAtkRange.SelectedItem) ... (bei langen Zeitraeumen etwas Geduld)"; $form.Cursor = 'WaitCursor'; $form.Refresh()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try { $lines = Invoke-RemoteSync (Get-RemoteScript 'AttackScan' @{ H = $h; SRC = ($srcs -join ' '); SRCC = ($srcs -join ',') }) } finally { $form.Cursor = 'Default' }
    $gridAtk.Rows.Clear(); $min = [int]$numAtkMin.Value; $shown = 0; $meta = $null
    $gridAtk.SuspendLayout()
    foreach ($l in $lines) {
        $p = "$l".Split('|')
        if ($p[0] -eq 'META') { $meta = $p; continue }
        if ($p[0] -ne 'ROW' -or $p.Count -lt 14) { continue }
        if ([int]$p[2] -lt $min) { continue }
        $first = if ([long]$p[7] -gt 0) { [DateTimeOffset]::FromUnixTimeSeconds([long]$p[7]).LocalDateTime } else { $null }
        $last = if ([long]$p[8] -gt 0) { [DateTimeOffset]::FromUnixTimeSeconds([long]$p[8]).LocalDateTime } else { $null }
        $i = $gridAtk.Rows.Add($false, $p[1], [int]$p[2], [int]$p[3], [int]$p[4], [int]$p[5], [int]$p[6], $first, $last, $p[9], [int]$p[10], [int]$p[11], $p[12], $p[13])
        $row = $gridAtk.Rows[$i]; $row.Tag = @{ Ip = $p[1]; Net = $p[9]; Status = $p[13] }
        switch ($p[13]) {
            'gesperrt' { $row.DefaultCellStyle.ForeColor = [System.Drawing.Color]::DarkRed; $row.Cells[0].ReadOnly = $true }
            'Whitelist' { $row.DefaultCellStyle.ForeColor = [System.Drawing.Color]::Gray; $row.Cells[0].ReadOnly = $true }
            'geschuetzt' { $row.DefaultCellStyle.ForeColor = [System.Drawing.Color]::Gray; $row.Cells[0].ReadOnly = $true }
            'Login OK!' { $row.DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(255, 243, 205) }
        }
        $shown++
    }
    $gridAtk.ResumeLayout()
    if ($meta) {
        $lblAtkInfo.Text = "$shown von $($meta[2]) IPs angezeigt (ab $min Versuchen)  |  $($meta[3]) Fehlversuche gesamt  |  $($meta[1]) Logzeilen in $([int]$sw.Elapsed.TotalSeconds) s  |  $(Get-Date -Format 'HH:mm')"
    } else {
        $lblAtkInfo.Text = 'Keine Auswertung erhalten – Details im Ausgabefenster.'
        $out.Clear(); $out.AppendText(($lines -join "`r`n"))
    }
}

function Get-AtkChecked { $gridAtk.EndEdit(); @($gridAtk.Rows | Where-Object { [bool]$_.Cells[0].Value -and -not $_.Cells[0].ReadOnly } | ForEach-Object { $_.Tag }) }

function Invoke-AtkBan([string[]]$Entries, [string]$What) {
    $Entries = @($Entries | Select-Object -Unique)
    $acts = @($Entries | ForEach-Object { "permadd|perm|-|$_" })
    if (-not (Test-F2bNeeded $acts)) { return }
    $list = if ($Entries.Count -gt 25) { (($Entries | Select-Object -First 25) -join "`n") + "`n… und $($Entries.Count - 25) weitere" } else { $Entries -join "`n" }
    if (-not (Confirm-Action "$($Entries.Count) $What auf $($script:Profile.Name) DAUERHAFT fuer alle Dienste sperren?`n`n$list`n`nWhitelist, eigene IP und interne Netze werden automatisch uebersprungen.")) { return }
    Invoke-BanActions $acts "Permanent sperren ($($Entries.Count) $What)"
    $okSet = @{}; foreach ($l in ($out.Text -split "`r?`n")) { if ($l -match '^OK\s+(\S+) wird permanent gesperrt') { $okSet[$Matches[1]] = $true } }
    foreach ($row in $gridAtk.Rows) {
        $t = $row.Tag; if (-not $t) { continue }
        if ($okSet.ContainsKey($t.Ip) -or $okSet.ContainsKey($t.Net)) {
            $row.Cells['Status'].Value = 'gesperrt'; $row.Cells[0].Value = $false; $row.Cells[0].ReadOnly = $true
            $row.DefaultCellStyle.ForeColor = [System.Drawing.Color]::DarkRed
        }
    }
}

$btnAtkScan.Add_Click({ Invoke-AttackScan })
$btnAtkMark.Add_Click({
    $min = [int]$numAtkMin.Value; $n = 0
    foreach ($row in $gridAtk.Rows) {
        if ($row.Cells[0].ReadOnly -or $row.Tag.Status -eq 'Login OK!') { continue }
        $v = [int]$row.Cells['Summe'].Value -ge $min; $row.Cells[0].Value = $v; if ($v) { $n++ }
    }
    $lblAtkInfo.Text = "$n IPs markiert (ab $min Versuchen, ohne Whitelist / erfolgreiche Logins / geschuetzte / gesperrte)"
})
$btnNetMark.Add_Click({
    $ni = [int]$numNetIps.Value; $ns = [int]$numNetSum.Value
    if ($ni -eq 0 -and $ns -eq 0) { [System.Windows.Forms.MessageBox]::Show('Bitte mindestens eine Grenze (IPs oder Versuche) groesser 0 setzen.') | Out-Null; return }
    $nets = @{}
    foreach ($row in $gridAtk.Rows) {
        $ok = ([int]$row.Cells['IPs im Netz'].Value -ge [Math]::Max($ni, 1)) -and ([int]$row.Cells['Summe im Netz'].Value -ge $ns) -and ([string]$row.Cells['Netz'].Value -notmatch ':')
        # einzeln schon gesperrte IPs zaehlen fuer die Netzsperre mit (die anderen Adressen im Netz sind ja noch offen)
        $blocked = ($row.Cells[0].ReadOnly -and $row.Tag.Status -ne 'gesperrt') -or $row.Tag.Status -eq 'Login OK!'
        if ($ok -and -not $blocked) { $row.Cells[0].ReadOnly = $false; $row.Cells[0].Value = $true; $nets[[string]$row.Cells['Netz'].Value] = $true }
        else { $row.Cells[0].Value = $false }
    }
    # Netze mit geschuetzten / Whitelist / Login-OK-Adressen nicht vorschlagen
    foreach ($row in $gridAtk.Rows) { if (($row.Cells[0].ReadOnly -and $row.Tag.Status -ne 'gesperrt') -or $row.Tag.Status -eq 'Login OK!') { [void]$nets.Remove([string]$row.Cells['Netz'].Value) } }
    foreach ($row in $gridAtk.Rows) { if (-not $nets.ContainsKey([string]$row.Cells['Netz'].Value)) { $row.Cells[0].Value = $false } }
    $lblAtkInfo.Text = "$($nets.Count) Netz(e) markiert (mind. $ni IPs und mind. $ns Versuche) – jetzt 'Markierte als Netz sperren'"
})
$btnAtkPerm.Add_Click({
    $sel = Get-AtkChecked
    if (-not $sel) { [System.Windows.Forms.MessageBox]::Show('Bitte zuerst IPs ankreuzen.') | Out-Null; return }
    $warn = @($sel | Where-Object { $_.Status -eq 'Login OK!' })
    if ($warn -and -not (Confirm-Action "Achtung: $($warn.Count) der markierten IPs hatten auch ERFOLGREICHE Logins (z. B. ein Familienmitglied mit falsch gespeichertem Passwort):`n$(($warn | ForEach-Object { $_.Ip }) -join "`n")`n`nTrotzdem fortfahren?")) { return }
    Invoke-AtkBan @($sel | ForEach-Object { $_.Ip }) 'IP(s)'
})
$btnAtkNet.Add_Click({
    $sel = Get-AtkChecked
    if (-not $sel) { [System.Windows.Forms.MessageBox]::Show('Bitte zuerst IPs ankreuzen.') | Out-Null; return }
    Invoke-AtkBan @($sel | ForEach-Object { $_.Net }) 'Netz(e)'
})
$btnAtkWild.Add_Click({
    $raw = $txtAtkWild.Text.Trim(); $entry = Convert-ToBlockEntry $raw
    if (-not $entry) { [System.Windows.Forms.MessageBox]::Show("Ungueltige Eingabe: '$raw'`n`nz. B. 45.148.10.121, 45.148.10.*, 45.148.*.* oder 45.148.0.0/16") | Out-Null; return }
    Invoke-AtkBan @($entry) 'Eintrag'; $txtAtkWild.Clear()
})

# --- Auto-Sperre: Status laden / speichern ---
function Update-AutobanView {
    $script:AutobanLoaded = $true
    if (-not (Test-Cap 'nft')) { return }
    $lines = Invoke-RemoteSync (Get-RemoteScript 'AutobanStatus')
    $conf = @{}; $st = @{}
    foreach ($l in $lines) { $p = "$l".Split('|', 2); if ($p[0] -eq 'CONF' -and $p[1] -match '^([A-Z0-9_]+)=(.*)$') { $conf[$Matches[1]] = $Matches[2].Trim('"') } elseif ($p.Count -eq 2) { $st[$p[0]] = $p[1] } }
    $script:AutobanInstalled = ($st.INST -eq '1')
    if ($conf.Count) {
        $chkAuto.Checked = ($conf.ENABLED -eq '1')
        if ($conf.WINDOW_HOURS -match '^\d+$' -and $script:AtkAutoMap.ContainsKey([int]$conf.WINDOW_HOURS)) { $cmbAutoW.SelectedItem = $script:AtkAutoMap[[int]$conf.WINDOW_HOURS] }
        # Grenze je Quelle, mit Rueckfall auf alte Konfiguration (THRESHOLD + SOURCES)
        $hasNew = $conf.Keys | Where-Object { $_ -like 'THRESH_*' }
        $src = " $($conf.SOURCES) "; $old = if ($conf.THRESHOLD -match '^\d+$') { [int]$conf.THRESHOLD } else { 20 }
        $pick = { param($key, $srcName) if ($hasNew) { if ($conf[$key] -match '^\d+$') { [int]$conf[$key] } else { 0 } } elseif ($src -like "* $srcName *") { $old } else { 0 } }
        $numASsh.Value  = [Math]::Min(100000, (& $pick 'THRESH_SSH' 'ssh'))
        $numASmtp.Value = [Math]::Min(100000, (& $pick 'THRESH_SMTP' 'smtp'))
        $numAImap.Value = [Math]::Min(100000, (& $pick 'THRESH_IMAP' 'imap'))
        $numAWeb.Value  = [Math]::Min(100000, (& $pick 'THRESH_WEB' 'web'))
        if ($conf.NET24_IPS -match '^\d+$') { $numAutoN.Value = [Math]::Min(256, [int]$conf.NET24_IPS) }
        $numAutoM.Value = if ($conf.NET24_SUM -match '^\d+$') { [Math]::Min(1000000, [int]$conf.NET24_SUM) } else { 0 }
    }
    $next = if ($st.NEXT) { $st.NEXT } else { '-' }
    $lastBan = if ([string]$st.LASTBAN -match '^\S+ (\d\d:\d\d):\d\d gesperrt (\S+)') { "$($Matches[2]) um $($Matches[1])" } else { '-' }
    if (-not $script:AutobanInstalled) { $lblAuto.Text = "Noch nicht eingerichtet.`n-> 'Einrichtung / Update' ausfuehren (einmalig, sudo-Passwort)." }
    else { $lblAuto.Text = "Timer: $($st.TIMER)`nNaechster Lauf: $next`nBisher automatisch gesperrt: $($st.COUNT)`nLetzte: $lastBan" }
    $lblAuto.ForeColor = if ($script:AutobanInstalled) { [System.Drawing.SystemColors]::ControlText } else { [System.Drawing.Color]::DarkRed }
}

$btnAutoSave.Add_Click({
    if (-not $script:AutobanInstalled) { [System.Windows.Forms.MessageBox]::Show('Die Auto-Sperre ist auf diesem Server noch nicht eingerichtet. Bitte zuerst "Einrichtung / Update" ausfuehren.') | Out-Null; return }
    $parts = @(@{ L = 'SSH'; V = [int]$numASsh.Value }, @{ L = 'SMTP'; V = [int]$numASmtp.Value }, @{ L = 'IMAP/POP'; V = [int]$numAImap.Value }, @{ L = 'Web'; V = [int]$numAWeb.Value } | Where-Object { $_.V -gt 0 } | ForEach-Object { "$($_.L) ab $($_.V)" })
    if (-not $parts -and $chkAuto.Checked) { [System.Windows.Forms.MessageBox]::Show('Bitte mindestens eine Quelle mit einer Grenze groesser 0 setzen (sonst wuerde die Auto-Sperre nichts tun).') | Out-Null; return }
    $wh = $AtkRanges[[string]$cmbAutoW.SelectedItem]
    $e = if ($chkAuto.Checked) { 1 } else { 0 }
    $msg = if ($e) { "Auto-Sperre EINSCHALTEN:`nEine IP wird alle 10 Minuten dauerhaft gesperrt, sobald innerhalb von $($cmbAutoW.SelectedItem) eine dieser Grenzen erreicht ist:`n  $($parts -join "`n  ")$(if ($numAutoN.Value -gt 0 -or $numAutoM.Value -gt 0) { "`n`nZusaetzlich ganze /24-Netze, wenn $(@($(if ($numAutoN.Value -gt 0) { "mind. $($numAutoN.Value) IPs" }), $(if ($numAutoM.Value -gt 0) { "mind. $($numAutoM.Value) Versuche" }) | Where-Object { $_ }) -join ' UND ') aus dem Netz kommen." })`n`nNie gesperrt werden: Whitelist, IPs mit erfolgreichem Login, interne Netze, Server-IPs." } else { 'Auto-Sperre AUSSCHALTEN? (Bisherige Sperren bleiben bestehen.)' }
    if (-not (Confirm-Action $msg)) { return }
    $form.Cursor = 'WaitCursor'
    # Rueckfall-Werte, falls auf dem Server noch die alten Skripte laufen (bis "Einrichtung / Update")
    $vals = @{ ssh = [int]$numASsh.Value; smtp = [int]$numASmtp.Value; imap = [int]$numAImap.Value; web = [int]$numAWeb.Value }
    $nz = @($vals.GetEnumerator() | Where-Object { $_.Value -gt 0 })
    $tmin = if ($nz) { ($nz | Measure-Object Value -Minimum).Minimum } else { 0 }
    $srcStr = (@('ssh', 'smtp', 'imap', 'web') | Where-Object { $vals[$_] -gt 0 }) -join ' '
    try { $r = Invoke-RemoteSync (Get-RemoteScript 'AutobanSave' @{ E = $e; W = $wh; TSSH = [int]$numASsh.Value; TSMTP = [int]$numASmtp.Value; TIMAP = [int]$numAImap.Value; TWEB = [int]$numAWeb.Value; N = [int]$numAutoN.Value; M = [int]$numAutoM.Value; TMIN = $tmin; SRC = $srcStr }) } finally { $form.Cursor = 'Default' }
    $out.Clear(); $out.AppendText("### Auto-Sperre speichern   [$($script:Profile.Name)]`r`n`r`n" + ($r -join "`r`n") + "`r`n")
    Update-AutobanView
})
$btnAutoRun.Add_Click({
    if (-not $script:AutobanInstalled) { [System.Windows.Forms.MessageBox]::Show('Bitte zuerst "Einrichtung / Update" ausfuehren.') | Out-Null; return }
    if (-not $chkAuto.Checked) { [System.Windows.Forms.MessageBox]::Show('Die Auto-Sperre ist ausgeschaltet – ein Durchlauf wuerde nichts tun. Erst einschalten und speichern.') | Out-Null; return }
    Start-Remote 'Auto-Sperre jetzt ausfuehren' (Get-RemoteScript 'AutobanRun') { Update-AutobanView }
})
$btnAutoLog.Add_Click({ Start-Remote 'Protokoll Auto-Sperre' (Get-RemoteScript 'AutobanLog') })
$btnAutoSetup.Add_Click({ Invoke-Setup })

# ---------------------------------------------------------------------------
# Tab: Software (Programme/Funktionen per Haken installieren/entfernen)
# ---------------------------------------------------------------------------
# Katalog sinnvoller Server-Programme. Pkg = apt-Paket(e) (erstes auch zur Erkennung).
# Svc = systemd-Dienst fuer "aktiv". Protect = darf ueber das Tool NICHT entfernt werden
# (SSH und Docker: Entfernen wuerde den Zugang bzw. alle Container zerstoeren).
$script:SwCatalog = @(
    @{ Key = 'openssh-server';      Name = 'OpenSSH-Server';  Cat = 'Sicherheit'; Pkg = 'openssh-server';      Svc = 'ssh';      Protect = $true;  Desc = 'Fernzugang per SSH – Grundlage dieses Tools (nicht entfernbar)' }
    @{ Key = 'fail2ban';            Name = 'fail2ban';        Cat = 'Sicherheit'; Pkg = 'fail2ban';            Svc = 'fail2ban';                   Desc = 'Sperrt IPs nach zu vielen Fehlversuchen (SSH/Mail)' }
    @{ Key = 'ufw';                 Name = 'ufw-Firewall';    Cat = 'Sicherheit'; Pkg = 'ufw';                 Svc = 'ufw';                        Desc = 'Einfache Firewall (Hinweis: Docker-Ports umgehen ufw)' }
    @{ Key = 'nftables';            Name = 'nftables';        Cat = 'Sicherheit'; Pkg = 'nftables';                                                Desc = 'Paketfilter – Basis der permanenten Sperrliste' }
    @{ Key = 'unattended-upgrades'; Name = 'Auto-Updates';    Cat = 'Sicherheit'; Pkg = 'unattended-upgrades';                                     Desc = 'Automatische Sicherheitsupdates im Hintergrund' }
    @{ Key = 'docker';              Name = 'Docker';          Cat = 'Infrastruktur'; Pkg = 'docker.io';        Svc = 'docker';   Protect = $true;  Desc = 'Container-Laufzeit (nicht entfernbar, wuerde alle Dienste loeschen)' }
    @{ Key = 'certbot';             Name = 'certbot';         Cat = 'Infrastruktur'; Pkg = 'certbot';                                              Desc = 'Let`s-Encrypt-Zertifikate (meist uebernimmt NPM das)' }
    @{ Key = 'needrestart';         Name = 'needrestart';     Cat = 'Diagnose';   Pkg = 'needrestart';                                            Desc = 'Zeigt, ob nach Updates ein Neustart noetig ist' }
    @{ Key = 'htop';                Name = 'htop';            Cat = 'Diagnose';   Pkg = 'htop';                                                   Desc = 'Uebersichtliche Prozess- und Lastanzeige' }
    @{ Key = 'ncdu';                Name = 'ncdu';            Cat = 'Diagnose';   Pkg = 'ncdu';                                                   Desc = 'Findet, was den Plattenplatz belegt' }
    @{ Key = 'lsof';                Name = 'lsof';            Cat = 'Diagnose';   Pkg = 'lsof';                                                   Desc = 'Zeigt offene Dateien und Ports' }
    @{ Key = 'net-tools';           Name = 'net-tools';       Cat = 'Diagnose';   Pkg = 'net-tools';                                              Desc = 'netstat, ifconfig und aehnliche Klassiker' }
    @{ Key = 'dnsutils';            Name = 'dig / nslookup';  Cat = 'Diagnose';   Pkg = 'dnsutils';                                               Desc = 'DNS abfragen (dig, nslookup) – gut fuer Mail-Checks' }
    @{ Key = 'mtr-tiny';            Name = 'mtr';             Cat = 'Diagnose';   Pkg = 'mtr-tiny';                                               Desc = 'Netzwerkpfad/Ping kombiniert (Verbindungsprobleme)' }
    @{ Key = 'git';                 Name = 'git';             Cat = 'Werkzeuge';  Pkg = 'git';                                                    Desc = 'Versionsverwaltung' }
    @{ Key = 'curl';                Name = 'curl';            Cat = 'Werkzeuge';  Pkg = 'curl';                                                   Desc = 'Dateien/HTTP von der Kommandozeile abrufen' }
    @{ Key = 'wget';                Name = 'wget';            Cat = 'Werkzeuge';  Pkg = 'wget';                                                   Desc = 'Dateien herunterladen' }
    @{ Key = 'rsync';               Name = 'rsync';           Cat = 'Werkzeuge';  Pkg = 'rsync';                                                  Desc = 'Dateien/Verzeichnisse effizient synchronisieren (Backups)' }
    @{ Key = 'tmux';                Name = 'tmux';            Cat = 'Werkzeuge';  Pkg = 'tmux';                                                   Desc = 'Terminal-Sitzungen offen halten (ueberlebt Verbindungsabbruch)' }
    @{ Key = 'jq';                  Name = 'jq';              Cat = 'Werkzeuge';  Pkg = 'jq';                                                     Desc = 'JSON in der Shell auswerten' }
    @{ Key = 'unzip';               Name = 'unzip';           Cat = 'Werkzeuge';  Pkg = 'unzip';                                                  Desc = 'ZIP-Archive entpacken' }
)
$script:SwLoaded = $false

# Erkennungsskript bauen: je Zeile "KEY|installiert(0/1)|aktiv(0/1 oder -)"
function Get-SwDetectScript {
    $head = @'
pk(){ dpkg-query -W -f='${Status}\n' "$1" 2>/dev/null | grep -q 'install ok installed' && echo 1 || echo 0; }
ac(){ systemctl is-active --quiet "$1" 2>/dev/null && echo 1 || echo 0; }
'@
    $lines = foreach ($it in $script:SwCatalog) {
        if ($it.Key -eq 'docker') {
            'echo "docker|$(command -v docker >/dev/null 2>&1 && echo 1 || echo 0)|$(ac docker)"'
        } else {
            $p0 = $it.Pkg.Split(' ')[0]
            $ac = if ($it.Svc) { '$(ac ' + $it.Svc + ')' } else { '-' }
            'echo "' + $it.Key + '|$(pk ' + $p0 + ')|' + $ac + '"'
        }
    }
    return $head + "`n" + ($lines -join "`n") + "`n"
}

$swTab = [System.Windows.Forms.TabPage]@{ Text = 'Software'; Padding = [System.Windows.Forms.Padding]::new(6) }
[void]$tabs.TabPages.Add($swTab)
$swLayout = [System.Windows.Forms.TableLayoutPanel]@{ Dock = 'Fill'; ColumnCount = 1; RowCount = 3 }
[void]$swLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Absolute', 40))
[void]$swLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Percent', 100))
[void]$swLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Absolute', 52))
$swTab.Controls.Add($swLayout)

$swTop = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; WrapContents = $false }
$lblSwInfo = [System.Windows.Forms.Label]@{ AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(6, 11, 0, 0); Text = 'Haken setzen = installieren, Haken entfernen = deinstallieren. Dann "Aenderungen anwenden".' }
$swTop.Controls.Add($lblSwInfo)
$swLayout.Controls.Add($swTop, 0, 0)

$gridSw = New-Grid @('Bereich', 'Programm', 'Zweck', 'Status')
$gridSw.Columns['Bereich'].FillWeight = 16; $gridSw.Columns['Programm'].FillWeight = 20
$gridSw.Columns['Zweck'].FillWeight = 44; $gridSw.Columns['Status'].FillWeight = 20
$grpSw = [System.Windows.Forms.GroupBox]@{ Text = 'Programme / Funktionen (Haken = installiert)'; Dock = 'Fill' }
$grpSw.Controls.Add($gridSw)
$swLayout.Controls.Add($grpSw, 0, 1)

$swBottom = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; WrapContents = $true }
$btnSwApply   = [System.Windows.Forms.Button]@{ Text = 'Aenderungen anwenden'; Width = 200; Height = 36; BackColor = [System.Drawing.Color]::FromArgb(255, 235, 230) }
$btnSwReset   = [System.Windows.Forms.Button]@{ Text = 'Haken zuruecksetzen'; Width = 170; Height = 36 }
$btnSwRefresh = [System.Windows.Forms.Button]@{ Text = 'Aktualisieren'; Width = 150; Height = 36 }
$swBottom.Controls.AddRange(@($btnSwApply, $btnSwReset, $btnSwRefresh))
$swLayout.Controls.Add($swBottom, 0, 2)
$script:tip.SetToolTip($btnSwApply, 'Installiert die neu angehakten und entfernt die abgehakten Programme – laeuft in einem Terminalfenster.')
$script:tip.SetToolTip($btnSwReset, 'Setzt die Haken auf den tatsaechlich installierten Stand zurueck (verwirft deine Auswahl).')
$script:tip.SetToolTip($btnSwRefresh, 'Liest erneut vom Server, was installiert/aktiv ist.')

function Update-SwView {
    $script:SwLoaded = $true
    $gridSw.Rows.Clear()
    if ($script:Caps.PKG -ne 'apt') {
        $lblSwInfo.Text = 'Dieser Reiter unterstuetzt nur Debian/Ubuntu (apt). Auf diesem Server nicht verfuegbar.'
        $btnSwApply.Enabled = $btnSwReset.Enabled = $btnSwRefresh.Enabled = $false
        return
    }
    $lblSwInfo.Text = 'Pruefe installierte Programme ...'; $form.Cursor = 'WaitCursor'; $form.Refresh()
    try { $lines = Invoke-RemoteSync (Get-SwDetectScript) } finally { $form.Cursor = 'Default' }
    $state = @{}
    foreach ($l in $lines) { if ("$l" -match '^([A-Za-z0-9._-]+)\|([01])\|([01-])$') { $state[$Matches[1]] = @{ Inst = ($Matches[2] -eq '1'); Act = ($Matches[3] -eq '1') } } }
    $gridSw.SuspendLayout()
    $nInst = 0
    foreach ($it in $script:SwCatalog) {
        $s = $state[$it.Key]; $inst = [bool]($s -and $s.Inst); $act = [bool]($s -and $s.Act); if ($inst) { $nInst++ }
        $status = if (-not $inst) { 'nicht installiert' } elseif (-not $it.Svc) { 'installiert' } elseif ($act) { 'aktiv' } else { 'installiert (Dienst aus)' }
        $i = $gridSw.Rows.Add($inst, $it.Cat, $it.Name, $it.Desc, $status)
        $row = $gridSw.Rows[$i]
        $row.Tag = @{ Key = $it.Key; Name = $it.Name; Pkg = $it.Pkg; Protect = [bool]$it.Protect; Installed = $inst }
        $script:tip.SetToolTip($gridSw, '')
        if ($it.Protect -and $inst) { $row.Cells[0].ReadOnly = $true; $row.DefaultCellStyle.ForeColor = [System.Drawing.Color]::Gray }
        if ($inst -and $it.Svc -and -not $act) { $row.Cells['Status'].Style.ForeColor = [System.Drawing.Color]::DarkOrange }
        elseif ($inst) { $row.Cells['Status'].Style.ForeColor = [System.Drawing.Color]::DarkGreen }
        else { $row.Cells['Status'].Style.ForeColor = [System.Drawing.Color]::DimGray }
    }
    $gridSw.ResumeLayout()
    $missing = @($script:SwCatalog | Where-Object { -not ($state[$_.Key] -and $state[$_.Key].Inst) }).Count
    $lblSwInfo.Text = "$nInst von $($script:SwCatalog.Count) installiert, $missing nicht installiert  |  Haken aendern, dann 'Aenderungen anwenden'  |  $(Get-Date -Format 'HH:mm')"
}

function Invoke-SwApply {
    if ($script:Caps.PKG -ne 'apt') { return }
    $gridSw.EndEdit()
    $instPkgs = @(); $instDocker = $false; $remPkgs = @(); $instLabels = @(); $remLabels = @()
    foreach ($row in $gridSw.Rows) {
        $t = $row.Tag; if (-not $t) { continue }
        $checked = [bool]$row.Cells[0].Value
        if ($checked -and -not $t.Installed) {
            if ($t.Key -eq 'docker') { $instDocker = $true } else { $instPkgs += $t.Pkg }
            $instLabels += $t.Name
        } elseif (-not $checked -and $t.Installed -and -not $t.Protect) {
            $remPkgs += $t.Pkg; $remLabels += $t.Name
        }
    }
    if (-not $instPkgs -and -not $instDocker -and -not $remPkgs) {
        [System.Windows.Forms.MessageBox]::Show('Keine Aenderungen – die Haken stimmen mit dem installierten Stand ueberein.') | Out-Null; return
    }
    $msg = "Auf $($script:Profile.Name) werden folgende Aenderungen ausgefuehrt:`n"
    if ($instLabels) { $msg += "`nInstallieren:`n  " + ($instLabels -join "`n  ") }
    if ($remLabels)  { $msg += "`n`nEntfernen:`n  " + ($remLabels -join "`n  ") + "`n(apt-get remove, Konfiguration bleibt erhalten)" }
    $msg += "`n`nLaeuft in einem Terminalfenster (ggf. sudo-Passwort). Fortfahren?"
    if (-not (Confirm-Action $msg)) { return }
    $parts = @('export DEBIAN_FRONTEND=noninteractive')
    if ($instPkgs -or $instDocker) { $parts += "${S}apt-get update" }
    if ($instPkgs) { $parts += "${S}apt-get install -y " + (($instPkgs -join ' ').Split(' ', [StringSplitOptions]::RemoveEmptyEntries) -join ' ') }
    if ($instDocker) { $parts += "${S}apt-get install -y docker.io && ${S}systemctl enable --now docker && ${S}usermod -aG docker `$(id -un)" }
    if ($remPkgs) {
        $parts += "${S}apt-get remove -y " + (($remPkgs -join ' ').Split(' ', [StringSplitOptions]::RemoveEmptyEntries) -join ' ')
        $parts += "${S}apt-get autoremove -y"
    }
    $parts += 'echo; echo "== FERTIG == Fenster schliessen und im Tool auf Aktualisieren klicken."'
    Open-Terminal 'Software installieren/entfernen' ($parts -join ' && ')
    $lblSwInfo.Text = 'Aenderungen laufen im Terminal – danach hier auf "Aktualisieren" klicken.'
}

$btnSwApply.Add_Click({ Invoke-SwApply })
$btnSwReset.Add_Click({ foreach ($row in $gridSw.Rows) { if ($row.Tag) { $row.Cells[0].Value = $row.Tag.Installed } } })
$btnSwRefresh.Add_Click({ Update-SwView })

# ---------------------------------------------------------------------------
# Tab: Traffic (historische Aufzeichnung der Verursacher)
# ---------------------------------------------------------------------------
function Format-Traffic([double]$b) {
    if ($b -ge 1e12) { ('{0:N2} TB' -f ($b / 1e12)) }
    elseif ($b -ge 1e9) { ('{0:N2} GB' -f ($b / 1e9)) }
    elseif ($b -ge 1e6) { ('{0:N1} MB' -f ($b / 1e6)) }
    elseif ($b -ge 1e3) { ('{0:N0} kB' -f ($b / 1e3)) }
    else { "$([long]$b) B" }
}
function New-PlainGrid([string[]]$Columns) {
    $g = [System.Windows.Forms.DataGridView]@{
        Dock = 'Fill'; AllowUserToAddRows = $false; AllowUserToDeleteRows = $false; RowHeadersVisible = $false
        ReadOnly = $true; SelectionMode = 'FullRowSelect'; AutoSizeColumnsMode = 'Fill'; AllowUserToResizeRows = $false
        BackgroundColor = [System.Drawing.SystemColors]::Window
    }
    foreach ($c in $Columns) { [void]$g.Columns.Add([System.Windows.Forms.DataGridViewTextBoxColumn]@{ HeaderText = $c; Name = $c; SortMode = 'NotSortable' }) }
    return $g
}

$trfTab = [System.Windows.Forms.TabPage]@{ Text = 'Traffic'; Padding = [System.Windows.Forms.Padding]::new(6) }
[void]$tabs.TabPages.Add($trfTab)
$trfLayout = [System.Windows.Forms.TableLayoutPanel]@{ Dock = 'Fill'; ColumnCount = 1; RowCount = 3 }
[void]$trfLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Absolute', 40))
[void]$trfLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Percent', 100))
[void]$trfLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new('Absolute', 56))
$trfTab.Controls.Add($trfLayout)

$trfTop = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; WrapContents = $false }
$TrfRanges = [ordered]@{ '24 Stunden' = 24; '7 Tage' = 168; '30 Tage' = 720 }
$cmbTrf = [System.Windows.Forms.ComboBox]@{ Width = 110; DropDownStyle = 'DropDownList'; Margin = [System.Windows.Forms.Padding]::new(3, 8, 3, 3) }
foreach ($k in $TrfRanges.Keys) { [void]$cmbTrf.Items.Add($k) }; $cmbTrf.SelectedItem = '7 Tage'
$btnTrfRefresh = [System.Windows.Forms.Button]@{ Text = 'Aktualisieren'; Width = 120; Height = 30; Font = [System.Drawing.Font]::new('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold) }
$btnTrfGraph = [System.Windows.Forms.Button]@{ Text = 'Verlauf (Text)'; Width = 120; Height = 30; Margin = [System.Windows.Forms.Padding]::new(6, 3, 3, 3) }
$btnTrfSample = [System.Windows.Forms.Button]@{ Text = 'Jetzt messen'; Width = 110; Height = 30; Margin = [System.Windows.Forms.Padding]::new(3, 3, 3, 3) }
$lblTrfInfo = [System.Windows.Forms.Label]@{ AutoSize = $true; Margin = [System.Windows.Forms.Padding]::new(8, 10, 0, 0); Text = 'Zeitraum waehlen, dann "Aktualisieren".' }
$trfTop.Controls.AddRange(@((New-Lbl 'Zeitraum:'), $cmbTrf, $btnTrfRefresh, $btnTrfGraph, $btnTrfSample, $lblTrfInfo))
$trfLayout.Controls.Add($trfTop, 0, 0)

$trfGrids = [System.Windows.Forms.TableLayoutPanel]@{ Dock = 'Fill'; ColumnCount = 3; RowCount = 1 }
[void]$trfGrids.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 33))
[void]$trfGrids.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 33.5))
[void]$trfGrids.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new('Percent', 33.5))
$trfLayout.Controls.Add($trfGrids, 0, 1)

$gridTd = New-PlainGrid @('Datum', 'Raus', 'Rein', 'Gesamt')
$gridTc = New-PlainGrid @('Container', 'Raus', 'Rein', 'Gesamt')
$gridTr = New-PlainGrid @('Gegenstelle (IP)', 'Raus', 'Rein', 'Gesamt')
foreach ($g in @($gridTd, $gridTc, $gridTr)) { foreach ($col in 'Raus', 'Rein', 'Gesamt') { $g.Columns[$col].DefaultCellStyle.Alignment = 'MiddleRight'; $g.Columns[$col].FillWeight = 22 } }
$gridTd.Columns['Datum'].FillWeight = 34; $gridTc.Columns['Container'].FillWeight = 40; $gridTr.Columns['Gegenstelle (IP)'].FillWeight = 40
$grpTd = [System.Windows.Forms.GroupBox]@{ Text = 'Gesamt pro Tag (vnstat)'; Dock = 'Fill' }; $grpTd.Controls.Add($gridTd)
$grpTc = [System.Windows.Forms.GroupBox]@{ Text = 'Top-Container im Zeitraum'; Dock = 'Fill' }; $grpTc.Controls.Add($gridTc)
$grpTr = [System.Windows.Forms.GroupBox]@{ Text = 'Top-Gegenstellen im Zeitraum'; Dock = 'Fill' }; $grpTr.Controls.Add($gridTr)
$trfGrids.Controls.Add($grpTd, 0, 0); $trfGrids.Controls.Add($grpTc, 1, 0); $trfGrids.Controls.Add($grpTr, 2, 0)
$script:tip.SetToolTip($grpTc, 'Pro Container gesendete/empfangene Daten (aus "docker stats", alle 10 Minuten gemessen). "Raus" = gesendet, das zaehlt Hetzner.')
$script:tip.SetToolTip($grpTr, 'Externe Gegenstellen (oeffentliche IPs), mit denen am meisten Daten getauscht wurden (aus conntrack).')

$trfBottom = [System.Windows.Forms.FlowLayoutPanel]@{ Dock = 'Fill'; WrapContents = $false }
$lblTrfStatus = [System.Windows.Forms.Label]@{ AutoSize = $false; Width = 760; Height = 48; Margin = [System.Windows.Forms.Padding]::new(3, 4, 0, 0); Text = 'Status wird geladen ...' }
$btnTrfSetup = [System.Windows.Forms.Button]@{ Text = 'Einrichtung / Update'; Width = 190; Height = 40; BackColor = [System.Drawing.Color]::FromArgb(255, 235, 230); Margin = [System.Windows.Forms.Padding]::new(6, 6, 3, 3) }
$trfBottom.Controls.AddRange(@($lblTrfStatus, $btnTrfSetup))
$trfLayout.Controls.Add($trfBottom, 0, 2)
$script:tip.SetToolTip($btnTrfSetup, 'Installiert vnstat + conntrack, schaltet die Byte-Zaehlung ein und richtet die Messung alle 10 Minuten ein (Terminal, sudo).')
if ($script:Caps.PKG -ne 'apt') { $btnTrfSetup.Enabled = $false; $script:tip.SetToolTip($btnTrfSetup, 'Automatische Einrichtung nur auf Debian/Ubuntu (apt).') }

$script:TrafficLoaded = $false; $script:TrafficInstalled = $false; $script:TrafficIface = ''

function Update-TrafficView {
    $script:TrafficLoaded = $true
    $form.Cursor = 'WaitCursor'; $form.Refresh()
    try {
        $st = @{}
        foreach ($l in (Invoke-RemoteSync (Get-RemoteScript 'TrafficStatus'))) { $p = "$l".Split('|', 2); if ($p.Count -eq 2) { $st[$p[0]] = $p[1] } }
        $script:TrafficInstalled = ($st.INST -eq '1' -and $st.VNSTAT -eq '1')
        $script:TrafficIface = $st.IFACE
        $vnstatOk = ($st.VNSTAT -eq '1'); $acctOn = ($st.ACCT -eq '1')
        $dbKb = if ($st.DBSIZE -match '^\d+$') { [int]([int64]$st.DBSIZE / 1024) } else { 0 }
        if (-not $script:TrafficInstalled) {
            $lblTrfStatus.Text = "Noch nicht eingerichtet (vnstat: $(if($vnstatOk){'ja'}else{'nein'}), Collector: $(if($st.INST -eq '1'){'ja'}else{'nein'}))." + "`n-> 'Einrichtung / Update' ausfuehren (einmalig, sudo-Passwort). Danach sammeln sich die Daten alle 10 Minuten."
            $lblTrfStatus.ForeColor = [System.Drawing.Color]::DarkRed
            $gridTd.Rows.Clear(); $gridTc.Rows.Clear(); $gridTr.Rows.Clear()
            $lblTrfInfo.Text = 'Noch keine Aufzeichnung. Bitte zuerst einrichten.'
            return
        }
        $lblTrfStatus.ForeColor = [System.Drawing.SystemColors]::ControlText
        $h = $TrfRanges[[string]$cmbTrf.SelectedItem]
        $lines = Invoke-RemoteSync (Get-RemoteScript 'TrafficReport' @{ H = $h })
        $sec = 0; $rep = @(); $vn = @()
        foreach ($l in $lines) {
            if ($l -eq '===REPORT===') { $sec = 1; continue }
            if ($l -eq '===VNSTAT===') { $sec = 2; continue }
            if ($sec -eq 1) { $rep += $l } elseif ($sec -eq 2) { $vn += $l }
        }
        # Verursacher (Container / Gegenstellen)
        $gridTc.Rows.Clear(); $gridTr.Rows.Clear(); $meta = $null
        foreach ($l in $rep) {
            $p = "$l".Split('|')
            if ($p[0] -eq 'M') { $meta = $p; continue }
            if ($p.Count -lt 4) { continue }
            $rx = [double]$p[2]; $tx = [double]$p[3]
            if ($p[0] -eq 'C') { [void]$gridTc.Rows.Add($p[1], (Format-Traffic $tx), (Format-Traffic $rx), (Format-Traffic ($rx + $tx))) }
            elseif ($p[0] -eq 'R') { [void]$gridTr.Rows.Add($p[1], (Format-Traffic $tx), (Format-Traffic $rx), (Format-Traffic ($rx + $tx))) }
        }
        # Gesamtverlauf pro Tag (vnstat JSON)
        $gridTd.Rows.Clear(); $totalTxt = ''
        try { $o = ($vn -join '') | ConvertFrom-Json } catch { $o = $null }
        if ($o -and $o.interfaces) {
            $ifObj = $o.interfaces | Where-Object { $_.name -eq $script:TrafficIface } | Select-Object -First 1
            if (-not $ifObj) { $ifObj = $o.interfaces | Select-Object -First 1 }
            $days = @($ifObj.traffic.day) | Sort-Object { [datetime]::new($_.date.year, $_.date.month, $_.date.day) } -Descending
            foreach ($d in ($days | Select-Object -First 35)) {
                $dt = [datetime]::new($d.date.year, $d.date.month, $d.date.day)
                [void]$gridTd.Rows.Add($dt.ToString('dd.MM.yyyy'), (Format-Traffic $d.tx), (Format-Traffic $d.rx), (Format-Traffic ([double]$d.rx + [double]$d.tx)))
            }
            if ($ifObj.traffic.total) { $totalTxt = "  |  gesamt seit Messbeginn: raus $(Format-Traffic $ifObj.traffic.total.tx), rein $(Format-Traffic $ifObj.traffic.total.rx)" }
        }
        $since = if ($meta -and [long]$meta[1] -gt 0) { [DateTimeOffset]::FromUnixTimeSeconds([long]$meta[1]).LocalDateTime.ToString('dd.MM. HH:mm') } else { '-' }
        $nwin = if ($meta) { $meta[3] } else { '0' }
        $lblTrfInfo.Text = "Zeitraum $($cmbTrf.SelectedItem): $nwin Messungen  |  letzte Messung $since$totalTxt"
        $acctWarn = if (-not $acctOn) { '  !! Byte-Zaehlung aus' } else { '' }
        $lblTrfStatus.Text = "Interface: $($script:TrafficIface)  |  Timer: $($st.TIMER)  |  naechster Lauf: $($st.NEXT)  |  conntrack-Byte-Zaehlung: $(if($acctOn){'an'}else{'AUS'})$acctWarn  |  DB: $dbKb KB" + "`nMisst alle 10 Minuten Container (docker stats) und Gegenstellen (conntrack). 'Raus' = gesendet."
    } finally { $form.Cursor = 'Default' }
}

$btnTrfRefresh.Add_Click({ Update-TrafficView })
$cmbTrf.Add_SelectedIndexChanged({ if ($script:TrafficLoaded) { Update-TrafficView } })
$btnTrfGraph.Add_Click({ Start-Remote 'Traffic-Verlauf (vnstat)' (Get-RemoteScript 'TrafficGraph') })
$btnTrfSample.Add_Click({
    if (-not $script:TrafficInstalled) { [System.Windows.Forms.MessageBox]::Show('Die Traffic-Messung ist noch nicht eingerichtet. Bitte zuerst "Einrichtung / Update" ausfuehren.') | Out-Null; return }
    Start-Remote 'Traffic jetzt messen' (Get-RemoteScript 'TrafficSample') { Update-TrafficView }
})
function Invoke-TrafficSetup {
    if ($script:Caps.PKG -ne 'apt') { [System.Windows.Forms.MessageBox]::Show('Automatische Einrichtung nur auf Debian/Ubuntu (apt).') | Out-Null; return }
    if (-not (Confirm-Action "Auf $($script:Profile.Name) wird die Traffic-Aufzeichnung eingerichtet:`n- Pakete vnstat und conntrack installieren`n- conntrack-Byte-Zaehlung einschalten (dauerhaft)`n- Collector + Timer (Messung alle 10 Minuten)`n- vnstat-Dienst fuer den Gesamtverlauf`n`nIm Terminal gibst du ggf. einmal dein sudo-Passwort ein. Fortfahren?")) { return }
    $setup = $TrafficSetupScript.Replace("`r`n", "`n").Replace('__TRAFFICB64__', $TrafficB64)
    $r = Invoke-RemoteSync ("umask 077; echo '" + (ConvertTo-B64 $setup) + "' | base64 -d > ~/.serveradmin-traffic-setup.sh && echo HOCHGELADEN")
    if (-not ($r -contains 'HOCHGELADEN')) { [System.Windows.Forms.MessageBox]::Show("Einrichtungsskript konnte nicht uebertragen werden:`n$($r -join "`n")") | Out-Null; return }
    Open-Terminal 'Einrichtung Traffic-Messung' "${S}bash ~/.serveradmin-traffic-setup.sh; rm -f ~/.serveradmin-traffic-setup.sh"
}
$btnTrfSetup.Add_Click({ Invoke-TrafficSetup })

$tabs.Add_SelectedIndexChanged({
    Set-SplitForTab
    if ($tabs.SelectedTab -eq $banTab) {
        if ($gridBans.Rows.Count -eq 0 -and $gridWl.Rows.Count -eq 0) { Update-BanView }
    } elseif ($tabs.SelectedTab -eq $catTab) {
        if (-not $script:Catalog) { Import-Catalog }
    } elseif ($tabs.SelectedTab -eq $atkTab) {
        if (-not $script:AutobanLoaded) { Update-AutobanView }
    } elseif ($tabs.SelectedTab -eq $swTab) {
        if (-not $script:SwLoaded) { Update-SwView }
    } elseif ($tabs.SelectedTab -eq $trfTab) {
        if (-not $script:TrafficLoaded) { Update-TrafficView }
    }
})

# ---------------------------------------------------------------------------
# Tab: Sonstiges
# ---------------------------------------------------------------------------
# Komplett-Einrichtung: fehlende Pakete installieren + Sperren/Auto-Sperre + Traffic in einem Rutsch
function Invoke-FullSetup {
    if ($script:Caps.PKG -ne 'apt') { [System.Windows.Forms.MessageBox]::Show('Die automatische Komplett-Einrichtung gibt es nur fuer Debian/Ubuntu (apt).') | Out-Null; return }
    if (-not (Confirm-Action "Komplett-Einrichtung auf $($script:Profile.Name) ($HostAlias):`n`n1) Fehlende Pakete installieren: nftables, fail2ban, vnstat, conntrack`n2) Permanente Sperrliste + Auto-Sperre einrichten (Auto-Sperre bleibt AUS)`n3) Traffic-Messung einrichten (alle 10 Minuten)`n`nBereits Vorhandenes bleibt erhalten. Im Terminal gibst du ggf. einmal dein sudo-Passwort ein.`n(Docker wird NICHT automatisch installiert - das geht im Reiter Software.)`n`nFortfahren?")) { return }
    $pkgCheck = @'
set +e
export DEBIAN_FRONTEND=noninteractive
echo "=================================================="
echo "  ServerAdmin - Komplett-Einrichtung"
echo "=================================================="
need=""
for pkg in nftables fail2ban vnstat conntrack; do
  dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'install ok installed' || need="$need $pkg"
done
command -v python3 >/dev/null 2>&1 || need="$need python3"
if [ -n "$need" ]; then
  echo ">> Fehlende Pakete werden installiert:$need"
  apt-get update && apt-get install -y $need && echo "   Pakete installiert." || echo "!! Paketinstallation mit Fehler - bitte Ausgabe pruefen."
else
  echo ">> Alle benoetigten Pakete sind bereits installiert."
fi
'@
    $full = $pkgCheck +
    "`necho; echo '>> Schritt 2: Sperrliste + Auto-Sperre ...'`n( set -e`n" + $SetupScript + "`n) && echo '>> Sperrliste/Auto-Sperre OK' || echo '!! Sperrliste/Auto-Sperre mit Fehler'`n" +
    "echo; echo '>> Schritt 3: Traffic-Messung ...'`n( set -e`n" + $TrafficSetupScript + "`n) && echo '>> Traffic-Messung OK' || echo '!! Traffic-Messung mit Fehler'`n" +
    "echo; echo '=================================================='; echo ' FERTIG - im Tool auf Aktualisieren klicken.'; echo '=================================================='`n"
    $full = $full.Replace("`r`n", "`n").Replace('__COLLECTB64__', $CollectB64).Replace('__PYB64__', $AttacksB64).Replace('__AUTOBANB64__', $AutobanB64).Replace('__TRAFFICB64__', $TrafficB64)
    $r = Invoke-RemoteSync ("umask 077; echo '" + (ConvertTo-B64 $full) + "' | base64 -d > ~/.serveradmin-full-setup.sh && echo HOCHGELADEN")
    if (-not ($r -contains 'HOCHGELADEN')) { [System.Windows.Forms.MessageBox]::Show("Einrichtungsskript konnte nicht uebertragen werden:`n$($r -join "`n")") | Out-Null; return }
    Open-Terminal 'Komplett-Einrichtung' "${S}bash ~/.serveradmin-full-setup.sh; rm -f ~/.serveradmin-full-setup.sh"
}

$p5 = New-Tab 'Sonstiges'
$btnFull = Add-Button $p5 'Server komplett einrichten…' { Invoke-FullSetup } 'Prueft den Server, installiert fehlende Pakete (nftables, fail2ban, vnstat, conntrack) und richtet Sperrliste, Auto-Sperre und Traffic-Messung ein' -Danger
if ($script:Caps.PKG -ne 'apt') { $btnFull.Enabled = $false; $script:tip.SetToolTip($btnFull, 'Automatische Komplett-Einrichtung nur auf Debian/Ubuntu (apt).') }
Add-Button $p5 'Server wechseln…' {
    Start-Process pwsh -ArgumentList '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath
    $form.Close()
} 'Zur Server-Auswahl' | Out-Null
Add-Button $p5 'Erkannte Ausstattung' {
    $out.Clear(); $out.AppendText("### Erkannte Ausstattung – $($script:Profile.Name) ($HostAlias)`r`n`r`n")
    foreach ($k in ($script:Caps.Keys | Sort-Object)) { $out.AppendText(('{0,-16} {1}' -f $k, $script:Caps[$k]) + "`r`n") }
    $out.AppendText(('{0,-16} {1}' -f 'SERVER_IP', $ServerIp) + "`r`n")
} | Out-Null
Add-Button $p5 'SSH-Terminal oeffnen' { Start-Process pwsh -ArgumentList '-NoExit', '-Command', "ssh $HostAlias" } | Out-Null
Add-Button $p5 'NPM-Admin per Tunnel (Port 81)' {
    Start-Process pwsh -ArgumentList '-NoExit', '-Command', "Write-Host 'Tunnel aktiv: http://localhost:8181  (Fenster schliessen = Tunnel beenden)' -ForegroundColor Cyan; ssh -N -L 8181:127.0.0.1:81 $HostAlias"
    Start-Sleep -Seconds 2; Start-Process 'http://localhost:8181'
} -Need 'npm' | Out-Null
Add-Button $p5 'Ausgabe kopieren' { if ($out.Text) { [System.Windows.Forms.Clipboard]::SetText($out.Text); $statusLabel.Text = 'Ausgabe in Zwischenablage kopiert' } } 'Z. B. um sie Claude zu zeigen' | Out-Null
Add-Button $p5 'Ausgabe speichern' {
    $dlg = [System.Windows.Forms.SaveFileDialog]@{ Filter = 'Text|*.txt'; FileName = "$($HostAlias)-$(Get-Date -Format 'yyyyMMdd-HHmm').txt" }
    if ($dlg.ShowDialog($form) -eq 'OK') { [IO.File]::WriteAllText($dlg.FileName, $out.Text); $statusLabel.Text = "Gespeichert: $($dlg.FileName)" }
} | Out-Null

$form.Add_Shown({
    Set-SplitForTab
    $out.AppendText("ServerAdmin – $($script:Profile.Name) ($HostAlias, $ServerIp)`r`n$($script:Caps.OS)`r`nErkannt: $capText`r`n`r`n")
    $out.AppendText("Ausgegraute Buttons gibt es auf diesem Server nicht (Maus darueber zeigt den Grund).`r`n")
    $out.AppendText("Rote Buttons aendern etwas und fragen vorher nach. Terminal-Aktionen oeffnen ein eigenes Fenster.`r`n")
    $out.AppendText("Fuer Analysen und groessere Aenderungen: in Claude Code /server aufrufen.`r`n`r`n")
    Start-Remote 'Gesundheitscheck' (Get-RemoteScript 'Health') { Update-ContainerList }
})
if ($Screenshots) {
    # Alle Tabs mit echten Daten fuellen und fotografieren (fuer die Anleitung)
    function Wait-Remote { $t0 = Get-Date; while ($script:Proc -and ((Get-Date) - $t0).TotalSeconds -lt 180) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }; Start-Sleep -Milliseconds 300; [System.Windows.Forms.Application]::DoEvents() }
    function Show-Tab($Tp) { $tabs.SelectedTab = $Tp; [System.Windows.Forms.Application]::DoEvents() }
    function Get-Tab([string]$Title) { $tabs.TabPages | Where-Object { $_.Text -eq $Title } | Select-Object -First 1 }
    function Invoke-DialogShot([scriptblock]$Open, [string]$Name) {
        $script:DlgName = $Name
        $dt = [System.Windows.Forms.Timer]@{ Interval = 1000 }
        $dt.Add_Tick({ $dt.Stop(); $d = [System.Windows.Forms.Application]::OpenForms | Where-Object { $_ -ne $form } | Select-Object -Last 1
            if ($d) { Protect-Form $d; Save-FormShot $d $script:DlgName; $d.DialogResult = 'Cancel'; $d.Close() } })
        $dt.Start(); & $Open
    }
    $form.Width = 1500; $form.Height = 940
    $shotTimer = [System.Windows.Forms.Timer]@{ Interval = 1500 }
    $shotTimer.Add_Tick({
        $shotTimer.Stop()
        try {
            Wait-Remote; Show-Tab (Get-Tab 'Gesundheit'); Protect-Form $form; Save-FormShot $form '01-gesundheit'
            Start-Remote 'Programm-Updates' (Get-RemoteScript 'AppUpdates'); Wait-Remote; Protect-Form $form; Save-FormShot $form '02-updates'
            Show-Tab (Get-Tab 'Zertifikate & Mail'); Start-Remote 'Zertifikate' (Get-RemoteScript 'Certs'); Wait-Remote; Protect-Form $form; Save-FormShot $form '03-zertifikate'
            Show-Tab (Get-Tab 'Container'); Update-ContainerList; if ($combo.Items.Count) { $combo.SelectedIndex = [Math]::Min(3, $combo.Items.Count - 1); $c = Get-Selected; Start-Remote "Info $($c.Name)" (Get-RemoteScript 'ContainerInfo' @{ C = $c.Name }); Wait-Remote }; Protect-Form $form; Save-FormShot $form '04-container'
            if (Test-Cap 'docker', 'npm') { Invoke-DialogShot { Show-NewServiceDialog @{ Title = 'Uptime Kuma'; Name = 'uptime-kuma'; Image = 'louislam/uptime-kuma:1'; Port = '3001'; Volumes = @('/app/data'); Env = @('TZ=Europe/Berlin'); Info = 'Beispiel: Ueberwachung von Webseiten und Diensten' } } '05-dienst-dialog' }
            Show-Tab $catTab; if (-not $script:Catalog) { Import-Catalog }; $txtCat.Text = 'uptime'; [System.Windows.Forms.Application]::DoEvents(); if ($lvCat.Items.Count) { $lvCat.Items[0].Selected = $true; Start-Sleep -Milliseconds 1500; [System.Windows.Forms.Application]::DoEvents() }; Protect-Form $form; Save-FormShot $form '06-katalog'
            Show-Tab (Get-Tab 'Sicherheit'); Start-Remote 'Offene Ports' (Get-RemoteScript 'Ports'); Wait-Remote; Protect-Form $form; Save-FormShot $form '07-sicherheit'
            Show-Tab $banTab; Update-BanView; Protect-Form $form; Save-FormShot $form '08-sperren'
            Show-Tab $atkTab; Invoke-AttackScan; Update-AutobanView; Protect-Form $form; Save-FormShot $form '09-angriffe'
            Show-Tab $swTab; Update-SwView; Protect-Form $form; Save-FormShot $form '11-software'
            Show-Tab $trfTab; Update-TrafficView; Protect-Form $form; Save-FormShot $form '12-traffic'
            Show-Tab (Get-Tab 'Sonstiges'); $out.Clear(); foreach ($k in ($script:Caps.Keys | Sort-Object)) { $out.AppendText(('{0,-16} {1}' -f $k, $script:Caps[$k]) + "`r`n") }; Protect-Form $form; Save-FormShot $form '10-sonstiges'
        } catch { Set-Content (Join-Path $Screenshots 'fehler.txt') "$($_.Exception.Message) @ $($_.InvocationInfo.ScriptLineNumber)" }
        $form.Close()
    })
    $form.Add_Shown({ $shotTimer.Start() })
}
if ($SelfTest) {
    # Selbsttest: alle Tabs durchschalten, lesende Funktionen aufrufen, Ergebnis in %TEMP%\serveradmin-selftest.log
    $script:StLog = Join-Path $env:TEMP 'serveradmin-selftest.log'; Set-Content $script:StLog "Selbsttest $(Get-Date) – $($script:Profile.Name)"
    $stTimer = [System.Windows.Forms.Timer]@{ Interval = 4000 }
    $stTimer.Add_Tick({
        $stTimer.Stop()
        foreach ($tp in $tabs.TabPages) {
            try { $tabs.SelectedTab = $tp; [System.Windows.Forms.Application]::DoEvents(); Add-Content $script:StLog "OK   Tab '$($tp.Text)'  Trenner=$($split.SplitterDistance)/$($split.Height)" }
            catch { Add-Content $script:StLog "FEHLER Tab '$($tp.Text)': $($_.Exception.Message)" }
        }
        try { $tabs.SelectedTab = $atkTab; Invoke-AttackScan; Add-Content $script:StLog "OK   Analyse: $($lblAtkInfo.Text)  Zeilen=$($gridAtk.Rows.Count)" } catch { Add-Content $script:StLog "FEHLER Analyse: $($_.Exception.Message)" }
        try { if ($gridAtk.Rows.Count) { $gridAtk.Sort($gridAtk.Columns['Summe'], 'Descending'); Add-Content $script:StLog "OK   Sortierung, Top: $($gridAtk.Rows[0].Cells['IP'].Value) = $($gridAtk.Rows[0].Cells['Summe'].Value)" } } catch { Add-Content $script:StLog "FEHLER Sortierung: $($_.Exception.Message)" }
        try { $btnAtkMark.PerformClick(); Add-Content $script:StLog "OK   Markieren: $($lblAtkInfo.Text)"; foreach ($r in $gridAtk.Rows) { $r.Cells[0].Value = $false } } catch { Add-Content $script:StLog "FEHLER Markieren: $($_.Exception.Message)" }
        try { $btnNetMark.PerformClick(); $nm = @($gridAtk.Rows | Where-Object { [bool]$_.Cells[0].Value } | ForEach-Object { $_.Cells['Netz'].Value } | Select-Object -Unique); Add-Content $script:StLog "OK   Netze markieren: $($lblAtkInfo.Text)  -> $($nm -join ', ')"; foreach ($r2 in $gridAtk.Rows) { $r2.Cells[0].Value = $false } } catch { Add-Content $script:StLog "FEHLER Netze markieren: $($_.Exception.Message) @ $($_.InvocationInfo.ScriptLineNumber)" }
        try { Update-AutobanView; Add-Content $script:StLog "OK   Auto-Sperre Grenzen: SSH=$($numASsh.Value) SMTP=$($numASmtp.Value) IMAP=$($numAImap.Value) Web=$($numAWeb.Value) Netz-IPs=$($numAutoN.Value) Netz-Summe=$($numAutoM.Value)" } catch { Add-Content $script:StLog "FEHLER Auto-Grenzen: $($_.Exception.Message) @ $($_.InvocationInfo.ScriptLineNumber)" }
        try { Update-AutobanView; Add-Content $script:StLog "OK   Auto-Sperre-Status: $($lblAuto.Text -replace "`n", ' | ')" } catch { Add-Content $script:StLog "FEHLER Auto-Sperre-Status: $($_.Exception.Message) @ Zeile $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())" }
        Add-Content $script:StLog 'ENDE'
        $form.Close()
    })
    $form.Add_Shown({ $stTimer.Start() })
}
$form.Add_FormClosing({ if ($script:Proc -and -not $script:Proc.HasExited) { try { $script:Proc.Kill() } catch {} } })

[void]$form.ShowDialog()
