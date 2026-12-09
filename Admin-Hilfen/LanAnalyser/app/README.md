# LanAnalyser

Eigenes Inventar-Tool für das Heimnetz: findet alle Geräte, sammelt Details und zeigt sie
logisch (ab der Fritzbox) und physisch (3 Etagen, L-Grundriss).

Version 0.2 – Discovery, beide Ansichten, SNMP, Windows-Inventar, Zeitplan und Meldungen.
Architektur und Ausbauplan: https://claude.ai/artifact/GdtEu83bn52U3BupW91SFD

## Start auf dem Windows-Notebook

Am einfachsten über das fertige Paket (Ordner `C:\Users\RobertHecker\Claude\LanAnalyser`, beim Weitergeben `LanAnalyser-Paket`): **`LanAnalyser.vbs`** doppelklicken.
Der Starter prüft beim ersten Mal, ob Python 3.11+ da ist (bietet sonst die Installation an), richtet die
Umgebung ein und startet LanAnalyser ohne Konsolenfenster. Beenden über den Knopf **⏻ Ende** in der Oberfläche.
Details in `ANLEITUNG.txt`.

Alternativ mit sichtbarem Konsolenfenster (zur Fehlersuche): `start.bat` doppelklicken.
Der Browser öffnet sich auf **http://localhost:8470**.

Fragt die Windows-Firewall beim ersten Start, ob Python im Netzwerk kommunizieren darf,
bitte für **private Netzwerke** erlauben. Sonst kommen die Antworten von mDNS, SSDP und NetBIOS nicht an.

Die Oberfläche ist standardmäßig nur auf diesem Rechner erreichbar (127.0.0.1).

## Ablageort auf Roberts Notebook

Seit 2026-11-10 liegt LanAnalyser bei den anderen Projekten unter:

```
C:\Users\RobertHecker\Claude\LanAnalyser\          (früher C:\Users\RobertHecker\Documents\LanAnalyser-Paket\)
  LanAnalyser.vbs, LanAnalyser als Administrator.vbs, Diagnose.cmd, ANLEITUNG.txt
  app\                                             Programm, data\ = alle Daten
  werkzeuge\                                       Lizenz-Generator (nicht weitergeben)
```

Im Code sind keine festen Pfade hinterlegt, alles wird relativ zum Ordner des Starters gefunden.
Der Ordner kann also beliebig verschoben werden. Beim Umzug:

1. LanAnalyser über **⏻ Ende** beenden (sonst ist die Datenbank `app\data\lananalyser.db` noch offen).
2. Den Ordner `LanAnalyser-Paket` nach `C:\Users\RobertHecker\Claude\` kopieren und dort in `LanAnalyser` umbenennen.
   **Ohne** `app\.venv` (wird beim ersten Start neu angelegt, ca. 1–2 Minuten). `app\data` unbedingt mitnehmen,
   inklusive `secret.key`.
3. Im neuen Ordner die Datei `app\data\shortcuts.done` löschen. Dann bietet der Starter beim nächsten Start
   neue Desktop-Verknüpfungen an. Die alten Verknüpfungen auf dem Desktop zeigen noch auf den alten Ordner,
   bitte löschen.
4. `LanAnalyser.vbs` im neuen Ordner doppelklicken. Die Lizenz bleibt gültig, sie hängt am Rechner, nicht am Ordner.
5. Wenn alles läuft: den alten Ordner `Documents\LanAnalyser-Paket` und den älteren Entwicklungsstand
   `Documents\LanAnalyser` löschen (die aktuellen Daten liegen im Paket unter `app\data`).

## Bedienungsanleitung

`LanAnalyser-Bedienungsanleitung.pdf` im Hauptordner (neben `app`), im Programm über **? Hilfe** (Route `/handbuch`).

## Erste Schritte

1. **Einstellungen**: Fritzbox-Benutzer und Passwort eintragen (siehe unten). Das Netz wird automatisch erkannt.
2. **Scan starten** (oben rechts). Ein Scan dauert je nach Netz 1 bis 3 Minuten.
3. **Logisch**: Baum ab der Fritzbox, Repeater mit ihren Geräten, Anschluss (LAN-Port oder WLAN-Band) als Kästchen.
4. **Physisch**: Geräte aus der rechten Liste auf den Grundriss ziehen. Etagen oben umschalten.
   Mit **Grundriss bearbeiten** lässt sich der Umriss drehen und spiegeln (Geräte und Mauern wandern mit),
   über Eckpunkte anpassen, Punkt für Punkt oder freihand neu zeichnen. Mauern und Freihand-Linien
   werden je Etage gespeichert und sind nur optisch. Strg+Z macht den letzten Schritt rückgängig.
5. Klick auf ein Gerät öffnet die Details. Dort lassen sich Name, Typ, Notizen und die Position im Baum
   („Hängt an“, z. B. hinter einem Switch) von Hand festlegen. Manuelle Angaben überschreibt kein Scan.

### Fritzbox vorbereiten

- **Heimnetz → Netzwerk → Netzwerkeinstellungen**: „Zugriff für Anwendungen zulassen“ aktivieren.
- **System → FRITZ!Box-Benutzer**: einen eigenen Benutzer anlegen, z. B. `lananalyser`, mit dem Recht
  „FRITZ!Box Einstellungen“. LanAnalyser liest damit nur.

Das Passwort wird verschlüsselt in der Datenbank gespeichert; der Schlüssel liegt getrennt in `data/secret.key`.

### Ohne Fritzbox oder mit älterem FRITZ!OS

LanAnalyser ist mit FRITZ!OS 8.40 entwickelt und getestet. Beim Start, bei jedem Scan und über
**Einstellungen → Fritzbox → „Fritzbox jetzt prüfen“** liest LanAnalyser die FRITZ!OS-Version aus und probiert jede
Fritzbox-Funktion einzeln aus. Was nicht geht, führt nicht mehr zu Fehlern, sondern wird in der Oberfläche als
„Benötigt FRITZ!OS 8.40 – deine Box hat …“ (bzw. „keine Fritzbox erreichbar“) angezeigt, mit dem Ersatzweg.

| Funktion | Ohne passende Fritzbox |
| --- | --- |
| Geräte finden, Namen, Hersteller, Typ | läuft weiter über Ping/ARP, DNS/NetBIOS, mDNS, SSDP, Port-Check, SNMP, MAC-Herstellerliste |
| Hardware/Software von Windows-Rechnern | unverändert über das Windows-Inventar |
| LAN/WLAN je Gerät | bei Windows-Rechnern aus deren Netzwerkkarten, sonst „unbekannt“ |
| Logischer Baum | Switch-Ports per SNMP, sonst direkt am Router; von Hand umhängen per Ziehen |
| Offline-Geräte | bleiben in der Datenbank; **Online-Verlauf** je Gerät (Detailansicht) aus den eigenen Scans |
| Internet-Auslastung, Verbrauch pro Gerät, Paketmitschnitt | nur über den Router möglich, Reiter zeigen einen Hinweis |

Der Online-Verlauf wird umso genauer, je öfter gescannt wird (Zeitplan). Er wird 90 Tage aufbewahrt.

**Testmodus (Admin):** Unter Einstellungen → Fritzbox lässt sich „FRITZ!OS 7.29 vortäuschen“ (sperrt Mesh-Topologie,
Verbrauch pro Gerät und Mitschnitt) oder „keine Fritzbox vortäuschen“ (sperrt alle Fritzbox-Abfragen) wählen, um die
Ausweichwege mit einer aktuellen Box auszuprobieren. Solange er aktiv ist, steht oben ein roter Hinweis mit „Testmodus beenden“.
Danach einen Scan starten, damit Baum und Geräte neu aufgebaut werden.

## Was Phase 1 erkennt

| Quelle | Liefert |
| --- | --- |
| Fritzbox (TR-064) | Modell, FRITZ!OS-Version, Seriennummer, WAN-Status, Gerätenamen, LAN/WLAN, Mesh-Topologie (welches Gerät an welchem Repeater/Port). Optional, siehe oben |
| Ping + ARP | Welche IPs aktiv sind, MAC-Adressen |
| DNS + NetBIOS | Gerätenamen, Windows-Name und Arbeitsgruppe |
| mDNS / Bonjour | Drucker, Apple-Geräte, Chromecast, Sonos, Smart Home mit Dienst und Modell |
| SSDP / UPnP | Hersteller, Modell, oft Seriennummer von Fernsehern, NAS, Mediaplayern |
| Port-Check (32 Ports) | Hinweise auf den Gerätetyp (Drucker, NAS, Windows, SPS, Proxmox …) |
| MAC-Herstellerliste (IEEE) | Hersteller; erkennt zufällige Privatsphäre-MACs von Handys |

Alle Abfragen sind nur lesend. Ein Scan läuft, wenn er in der Oberfläche gestartet wird oder der Zeitplan es vorsieht.

## Zeitplan und Meldungen

Unter **Scan → Zeitplan** beliebig viele Regeln anlegen: Wochentage wählen, dann entweder „wiederholen alle“
(5 Minuten bis 12 Stunden, optional nur in einem Zeitfenster wie 7–19 Uhr) oder „zu festen Uhrzeiten“ (z. B. 08:00, 18:00).
Vorlagen gibt es für die üblichen Fälle. Je Regel lässt sich wählen, ob der langsamere Windows-Tiefenscan mitläuft;
für kurze Intervalle besser aus. Die Vorschau zeigt die nächsten Läufe. LanAnalyser muss dafür laufen.

**Meldungen** entstehen bei jedem Scan: neues Gerät, Gerät nicht mehr erreichbar (nach einstellbarer Zeit) und wieder da,
IP-Adresse geändert, Software installiert/aktualisiert/entfernt, fehlende Updates, Speicherplatz knapp,
Defender-Echtzeitschutz oder Firewall aus, Scan-Fehler. Welche Arten gemeldet werden, ist einstellbar;
für einzelne Geräte (z. B. Handys) lassen sich Meldungen in der Detailansicht abschalten.

## SNMP (Switches, Drucker)

LanAnalyser fragt per SNMP v2c (nur lesend) alle gefundenen Geräte ab. Ohne eigene Einstellung wird die
Community `public` versucht. Für die TP-Link-Switches in deren Weboberfläche unter **Maintenance → SNMP**
SNMP einschalten und eine Read-Only-Community anlegen, diese dann in LanAnalyser unter Einstellungen → SNMP eintragen.

Ergebnis: Switch-Ports mit Status, Geschwindigkeit, VLAN und angeschlossenen Geräten (aus den MAC-Tabellen),
LLDP-Nachbarn, VLANs, Routing-Tabelle, Laufzeit, Firmware, Seriennummer; bei Druckern Toner/Tinte, Seitenzähler,
Schächte und Störungen. Im logischen Baum hängen Geräte dann am richtigen Switch-Port.

## Windows-Tiefenscan

Pro Windows-Rechner: Hardware (CPU, RAM-Module, Mainboard, BIOS, Datenträger mit Zustand, Monitore mit
Seriennummer und Baujahr, Peripherie), Betriebssystem, installierte Software mit Änderungen seit dem letzten
Scan, Hotfixes und auf Wunsch fehlende Updates, Lizenzschlüssel, Virenschutz, Firewall, BitLocker, TPM,
Autostart, Dienste, angemeldete und lokale Benutzer/Gruppen sowie Fehler und Warnungen der letzten 7 Tage.

- **Dieser Rechner** wird direkt gelesen. Für BitLocker, SMART und Secure Boot `start.bat` per Rechtsklick
  „Als Administrator ausführen“.
- **Andere Rechner** per WinRM: dort einmalig in einer Administrator-PowerShell `Enable-PSRemoting -Force`
  ausführen und in LanAnalyser unter Einstellungen → Windows einen lokalen Administrator hinterlegen.
- BitLocker-Wiederherstellungsschlüssel werden nur verschlüsselt gespeichert und erst auf Knopfdruck angezeigt.
- In der Detailansicht eines PCs holt „Inventar abrufen“ die Daten sofort, ohne kompletten Netzwerk-Scan.

## Lizenz / Geräteprüfung

LanAnalyser läuft nur auf Geräten, die du freigeschaltet hast. Beim ersten Start auf einem neuen
Gerät zeigt die Oberfläche einen Lizenzbildschirm mit einer **Geräte-ID** (Format `LA-XXXX-XXXX-XXXX-XX`,
ein Fingerabdruck des Rechners). Ohne gültige Lizenz sind alle Daten gesperrt.

Freischalten auf zwei Wegen:
- **Lizenzschlüssel:** Der Nutzer schickt dir seine Geräte-ID, du erzeugst damit im
  `werkzeuge/Lizenz-Generator.html` einen Schlüssel und schickst ihn zurück. Der Nutzer trägt ihn
  im Lizenzbildschirm ein. Der Schlüssel wird in `data/` gespeichert, danach startet LanAnalyser direkt.
- **Feste Freigabe:** Die Geräte-ID in `lananalyser/license.py` in die Liste `APPROVED` eintragen.

**Einrichten (einmalig):** In `lananalyser/license.py` steht oben `SECRET = "mein-geheimes-kennwort-2026"`.
Ändere das auf einen eigenen Wert und trage **denselben** Wert im Lizenz-Generator ein. Aus dem SECRET
werden die Schlüssel berechnet; es gehört nicht in die verteilte Datei bzw. nur du kennst es.
Dein **eigenes** Notebook schaltest du genauso frei (Geräte-ID in den Generator, Schlüssel eintragen)
oder du trägst seine ID in `APPROVED` ein.

Hinweis: Das verhindert einfaches Weitergeben, ist aber kein echter Kopierschutz – der Quellcode liegt offen.

## Datensicherung (Einstellungen → Datensicherung)

- **Sichern**: schreibt eine ZIP-Datei `LanAnalyser-Backup_<Datum>_<Bezeichnung>.zip` in den Backup-Ordner.
  Standard ist `backups` neben dem Ordner `app` (bei Robert `C:\Users\RobertHecker\Claude\LanAnalyser\backups`),
  einstellbar z. B. auf ein NAS oder einen USB-Stick. Inhalt: Datenbank, `secret.key`, Fritzbox-Mesh, `meta.json`.
  Paketmitschnitte (`data\captures`) sind nicht enthalten.
- **Sichern + leeren**: sichert und löscht dann Geräte, Details, Scan-Verlauf, Meldungen, Online-Verlauf und Verbrauch.
  Einstellungen, Zugangsdaten, Lizenz, Etagen, Grundriss und Zeitplan bleiben. Danach einen Scan starten.
- **Wiederherstellen**: ersetzt den aktuellen Stand durch die Sicherung. Vorher wird automatisch eine Sicherung
  „vor-Wiederherstellung“ angelegt. Lizenzschlüssel und Backup-Ordner des Rechners bleiben erhalten.
- Während eines Scans, Mitschnitts oder Windows-Inventars sind Leeren und Wiederherstellen gesperrt.
- Achtung: Die ZIP enthält den Schlüssel zu den gespeicherten Passwörtern. Sicherungen nicht weitergeben.

## Später: 24/7-Server (Linux mit Docker)

```
docker compose up -d
```

Danach erreichbar unter `http://<server-ip>:8470`. Der Container nutzt `network_mode: host`,
damit ARP, mDNS und SSDP das Heimnetz sehen. Zum Umziehen den Ordner `data/` vom Notebook mitnehmen.
Hinweis: Ohne Login (kommt in Phase 7) ist die Oberfläche dann für alle im Heimnetz erreichbar.

Docker Desktop auf Windows ist für den Scan nicht geeignet, weil es hinter NAT läuft.

## Aufbau

```
lananalyser/
  main.py          Web-API (FastAPI)
  scanner.py       Scan-Ablauf und Zusammenführung
  schedule.py      Zeitplan (Regeln, Planer-Thread)
  events.py        Meldungen
  classify.py      Gerätetyp-Erkennung
  db.py            SQLite-Datenbank (data/lananalyser.db)
  secretstore.py   verschlüsselte Zugangsdaten
  collectors/      je Protokoll ein Modul (ping, arp, names, mdns, ssdp, ports, oui, fritzbox, local)
  fritzcaps.py     FRITZ!OS-Version und welche Fritzbox-Funktionen gehen
web/               Oberfläche (HTML/CSS/JavaScript, kein Build-Schritt)
data/              Datenbank, Schlüssel, Herstellerliste (wird angelegt)
```

## Nächste Phasen

2. Windows-Tiefenscan (Hardware, Software, Updates, Dienste, Benutzer, Sicherheit, Ereignisse)
3. SNMP für Drucker und Switches (Toner, Seitenzähler, Switch-Port-Zuordnung, VLANs)
4. Linux, macOS, NAS per SSH
5. VM-Hosts (ESXi, Hyper-V, Proxmox)
6. OT / SPS (nur lesend)
7. Login, Umzug auf den Server
