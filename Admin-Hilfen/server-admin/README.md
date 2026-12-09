# ServerAdmin 2.3

Klick-Werkzeug für Windows zur Verwaltung von Linux-Servern über SSH – für Docker, Mailcow, Nginx Proxy Manager, nginx/Apache, Postfix/Dovecot, fail2ban und nftables.
Die ausführliche Bedienungsanleitung mit Bildern steht in **`ServerAdmin-Anleitung.pdf`**.

## Kurzüberblick

| Tab | Was er kann |
|---|---|
| **Gesundheit** | Last, Speicher, Platte, Dienste (inkl. Absturzschleifen), Container, Zertifikate; Programm-Updates prüfen (Mailcow, Container-Images, Pakete, PHP, ISPConfig); System-Updates, Webserver neu laden, Neustart |
| **Zertifikate & Mail** | Zertifikate aller Hostnamen (NPM, nginx, Apache, Mailcow) und Mail-Ports; Mail-Warteschlange, Zustellungen, DNS-Check (MX, SPF, DKIM, DMARC, SRV, PTR); **Blacklist-Check** (DNSBL) einer IP; Mailcow sichern + aktualisieren |
| **Container** | Info, Logs, Neustart, Stopp, Start, Projekt aktualisieren (pull + up, erzwingt Neuerstellung), neuen Dienst bereitstellen |
| **App-Katalog** | ~870 Docker-Apps (Portainer-Templates), Suche, Kategorien, Installation per Klick – ohne offene Ports, Zugriff über NPM |
| **Sicherheit** | offene Ports, Anmeldungen/SSH-Versuche, ufw, eigene IP |
| **Sperren & Whitelist** | fail2ban- und Mailcow-Sperren ansehen/aufheben, Whitelist, permanente Sperrliste (nftables, auch Wildcards wie `45.148.*.*`) |
| **Angriffe** | Log-Analyse pro IP (SSH, SMTP, IMAP/POP, Web) über frei wählbaren Zeitraum, Sperren per Haken/Netz/Wildcard, **Auto-Sperre** (alle 10 Minuten auf dem Server) |
| **Software** | Server-Programme per Haken installieren/deinstallieren (ssh, fail2ban, ufw, nftables, Docker, certbot, htop, needrestart u. a.); erkennt beim Öffnen, was installiert/aktiv ist. Nur Debian/Ubuntu (apt) |
| **Traffic** | Historische Traffic-Aufzeichnung: Gesamtverlauf pro Tag (vnstat) und **Top-Verursacher** – pro Container (docker) und pro Gegenstelle/Ziel-IP (conntrack), gemessen alle 10 Minuten auf dem Server |
| **Sonstiges** | **Server komplett einrichten** (fehlende Pakete installieren + Sperren/Auto-Sperre/Traffic einrichten), Server wechseln, erkannte Ausstattung, SSH-Terminal, NPM-Tunnel, Ausgabe kopieren/speichern |

Buttons, die auf einem Server keinen Sinn ergeben, sind ausgegraut. **Rote** Buttons ändern etwas und fragen vorher nach.

## Voraussetzungen

- Windows 10/11 mit **PowerShell 7** (`winget install Microsoft.PowerShell`) und dem eingebauten **OpenSSH-Client**
- Server: Linux mit bash, systemd und python3 (getestet: Ubuntu 24.04/26.04), SSH-Zugang mit Schlüssel, ein Benutzer mit sudo
- optional auf dem Server: Docker, Mailcow, Nginx Proxy Manager, fail2ban, nftables

## Installation

1. ZIP entpacken, z. B. nach `C:\Tools\ServerAdmin`.
2. Doppelklick auf **`ServerAdmin starten.cmd`**.
3. **Neu…** → Name, Host/IP, Benutzer, Port eintragen. Das Tool legt einen eigenen SSH-Schlüssel (`~/.ssh/serveradmin_ed25519`) und den Alias in `~/.ssh/config` an und überträgt den Schlüssel (einmal Server-Passwort eingeben).
4. **Verbinden**.
5. Für Sperren/Whitelist/Auto-Sperre einmal **„Einrichtung (einmalig)“** ausführen (sudo-Passwort).

## Dateien

| Datei | Zweck |
|---|---|
| `ServerAdmin.ps1` | das Programm |
| `ServerAdmin starten.cmd` | Start per Doppelklick (ohne Konsolenfenster) |
| `collect.sh`, `attacks.py`, `autoban.sh` | Log-Auswertung und Auto-Sperre (werden auf den Server übertragen) |
| `traffic.py` | Traffic-Collector (Container + Gegenstellen, wird auf den Server übertragen) |
| `servers.example.json` | Beispiel für die Serverliste |
| `servers.json` | deine Serverliste (wird beim ersten „Neu…“ angelegt) |
| `catalog.json` | Zwischenspeicher des App-Katalogs (wird automatisch geladen) |
| `LIZENZ.txt` | Nutzungsbedingungen |

## Was auf dem Server angelegt wird

Nur durch „Einrichtung (einmalig)“ bzw. „Einrichtung / Update“:

- `/etc/serveradmin/blocklist.txt` + `blocklist.nft` – permanente Sperrliste (nftables-Tabelle `inet serveradmin`), Dienst `serveradmin-blocklist`
- `/usr/local/sbin/serveradmin-autoban`, `/usr/local/lib/serveradmin/` – Auto-Sperre, Timer `serveradmin-autoban.timer`, Einstellungen `/etc/serveradmin/autoban.conf`, Protokoll `/var/log/serveradmin-autoban.log`
- `/etc/fail2ban/jail.d/zz-serveradmin-whitelist.local` – Whitelist für fail2ban
- `/etc/sudoers.d/serveradmin` – erlaubt genau die nötigen Befehle ohne Passwort

**Notfall** (falls man sich ausgesperrt hat, über die Konsole des Hosters): `sudo nft delete table inet serveradmin`

## Kommandozeile

```powershell
pwsh -File ServerAdmin.ps1 -Server <alias> -Run Detect      # erkannte Ausstattung
pwsh -File ServerAdmin.ps1 -Server <alias> -Run Health      # Gesundheitscheck als Text
pwsh -File ServerAdmin.ps1 -Server <alias> -SelfTest        # Fenster-Selbsttest -> %TEMP%\serveradmin-selftest.log
```

Weitere Aktionen: `AppUpdates, Updates, Certs, MailQueue, MailLog, DnsCheck (-Domain x), ContainerList, ContainerStats, Ports, Logins, BanList`.

## Hinweise

- Das Tool speichert **keine Passwörter**. Aktionen, die ein sudo-Passwort brauchen, öffnen ein eigenes Terminal.
- Docker veröffentlichte Ports umgehen die Firewall (ufw). Neue Dienste aus dem Tool werden deshalb **ohne** offene Ports angelegt und über den Nginx Proxy Manager erreichbar gemacht.
- Die App-Vorlagen stammen aus einer Community-Sammlung – vor dem Installieren die Projektseite ansehen.

## Neu in 2.3

- **Neuer Tab „Traffic“**: baut auf dem Server eine historische Traffic-Datenbank auf und zeigt die **Verursacher**. Beantwortet „wer verbraucht meinen Traffic?“ – wichtig z. B. bei Warnungen des Rechenzentrums.
  - **Gesamtverlauf** pro Stunde/Tag/Monat über **vnstat** (wie es auch der Hoster misst), inkl. Textgrafik.
  - **Top-Container** – pro Docker-Container gesendete/empfangene Bytes (präzise aus `/proc/<pid>/net/dev`, alle 10 Minuten).
  - **Top-Gegenstellen** – externe Ziel-/Quell-IPs, mit denen am meisten Daten getauscht wurden (aus conntrack-Byte-Zählung).
- „Einrichtung / Update“ installiert vnstat + conntrack, schaltet die Byte-Zählung ein und legt einen Timer (alle 10 Min) an. „Raus“ = gesendet (das zählt der Hoster meist).
- **Neuer Button „Server komplett einrichten…“** (Tab Sonstiges): prüft den Server, installiert in einem Rutsch fehlende Pakete (nftables, fail2ban, vnstat, conntrack) und richtet danach Sperrliste, Auto-Sperre und Traffic-Messung ein. Bereits Vorhandenes bleibt erhalten; Docker wird nicht automatisch installiert (dafür der Tab Software).
- **Neuer Button „Blacklist-Check (IP)“** (Tab Zertifikate & Mail): prüft eine IP (voreingestellt der aktuelle Server) gegen die wichtigsten Spam-Blacklists (Spamhaus, Barracuda, SpamCop, SORBS, NiX Spam, PSBL, UCEPROTECT, CBL), zeigt Reverse-DNS/FCrDNS und bei Treffern die Delisting-Links. Läuft lokal über den Resolver des PCs.

## Neu in 2.2

- **Neuer Tab „Software“**: Programme/Funktionen per Haken installieren und deinstallieren. Beim Öffnen prüft das Tool für jeden Eintrag, ob er installiert und (bei Diensten) aktiv ist, und setzt die Haken entsprechend. „Änderungen anwenden“ installiert die neu angehakten und entfernt die abgehakten Programme in einem Terminal (`apt-get`).
- Enthaltene Programme u. a.: OpenSSH-Server, fail2ban, ufw, nftables, unattended-upgrades, Docker, certbot, needrestart, htop, ncdu, lsof, net-tools, dnsutils, mtr, git, curl, wget, rsync, tmux, jq, unzip.
- **OpenSSH-Server und Docker sind gegen Entfernen geschützt** (das würde den Zugang bzw. alle Container zerstören). Der Tab arbeitet nur auf Debian/Ubuntu (apt).

## Neu in 2.1

- **Auto-Sperre mit eigener Grenze je Quelle** (SSH, SMTP, IMAP/POP, Web; 0 = aus). Eine IP wird gesperrt, sobald eine Quelle ihre Grenze erreicht – so lässt sich z. B. Web erst ab 100 Treffern sperren, SSH schon ab 10.
- Cloudflare-Netze (iCloud Private Relay / WARP) sind fest geschützt und werden nie gesperrt.
- Ausgabebereich passt sich je Tab automatisch an; der Trenner merkt sich die eigene Position (Doppelklick = zurück zur Automatik).
- „Projekt aktualisieren“ erstellt hängende Container sicher neu; Status **NEU** zeigt an, wenn ein Container noch mit dem alten Image läuft.
- Bedienungsanleitung als PDF, Lizenzdatei, Start mit leerer Serverliste und eigenem SSH-Schlüssel für die Weitergabe.

## Lizenz

© 2026 Robert Hecker. Private und geschäftliche Nutzung kostenlos; Weitergabe nur unverändert und mit Namensnennung; keine Gewährleistung. Einzelheiten in `LIZENZ.txt`.

Version 2.3 · 25.11.2026
