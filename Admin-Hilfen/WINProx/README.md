# WinProx – Proxmox VE unter Windows verwalten

WinProx ist ein Windows-Programm (C#/.NET 8, Avalonia), das einen Proxmox-VE-Server oder -Cluster
so verwaltet wie die Proxmox-Weboberfläche. **Alle Aktionen laufen auf dem Server**: Die GUI schickt nur
API- bzw. SSH-Befehle. Ein ISO-Download z. B. läuft über den API-Endpunkt `download-url` – der Proxmox-Server lädt
die Datei selbst aus dem Internet, sie geht nie über den Windows-PC.

## Funktionen

| Bereich | Was geht |
|---|---|
| Anmeldung | Benutzer/Passwort (pam/pve), 2FA-TOTP, API-Token, Profile, Passwort optional per Windows-DPAPI gespeichert, Zertifikat-Pinning (Trust on first use) |
| Datacenter | Cluster-Status, Zusammenfassung, Benutzer (anlegen, sperren, Passwort, löschen), Berechtigungen (ACL), Backup-Jobs (anlegen, löschen, sofort ausführen) |
| Node | CPU/RAM/Disk/Uptime live + Verlauf, Neustart/Herunterfahren, Netzwerk (Bridges anlegen/löschen, übernehmen/verwerfen), Storage-Übersicht, apt-Updates, Syslog, **SSH-Shell** (SSH.NET) mit Schnellbefehlen, Shell im Browser |
| VM / LXC | Start, Herunterfahren, Stopp, Neustart, Pause/Fortsetzen, Konsole (noVNC im Browser), Klonen, Migrieren, Vorlage, Löschen; Konfiguration bearbeiten + beliebige Option setzen (Hardware hinzufügen); ISO wechseln; Snapshots (erstellen, Rollback, löschen); Backups (jetzt sichern, wiederherstellen, löschen) |
| Storage | Inhalt filtern/löschen, **Datei per URL direkt auf den Server laden** (ISO, CT-Vorlage, Import-Image, mit Prüfsumme), offizielle **LXC-Vorlagen** direkt auf den Server laden |
| Erstellen | Assistent für neue VMs (ISO, OS-Typ, UEFI/TPM für Windows, Disk, Netz, VLAN) und Container (Vorlage, Passwort/SSH-Key, IP, Nesting) |
| Aufgaben | Liste der Server-Tasks mit Log und Abbrechen; jede Aktion wird bis zum Ende verfolgt |
| Testserver | **Proxmox VE in Hyper-V installieren** (Startbildschirm): Debian-13-Cloud-Image + Cloud-Init + offizielle Proxmox-auf-Debian-Installation, Nested Virtualization, NAT- oder externes Netz, danach direkt verbinden; Quelle wählbar (aktuelles Debian, Image aus der Bibliothek, eigene VHD/VHDX oder Proxmox-ISO mit begleiteter Installation von Hand); abgebrochene Installationen fortsetzen |
| Vorhandenes Debian | **Proxmox auf vorhandenem Debian 13 installieren** per SSH (root oder sudo), mit Vorprüfung |
| Image-Bibliothek | Debian 12/13 (Cloud), Debian-Netinstall, Ubuntu Server 24.04, Proxmox-ISO laden und wiederverwenden; eigene Hyper-V-VMs daraus erstellen (Cloud-Init, ISO oder eigene VHDX) |
| Hilfe & Lizenz | Bebilderte Hilfe (21 Kapitel, mit Schritt-für-Schritt-Anleitungen für die erste VM und den ersten Container) und Lizenzhinweis (Freeware) im Programm |

## Starten

* Fertige Datei: `WinProx.exe` (Windows x64, eigenständig, kein .NET nötig). Doppelklick genügt.
* Selbst bauen (Windows, .NET 8 SDK):
  ```powershell
  dotnet run --project src/WinProx.App
  # eigenständige EXE erzeugen:
  dotnet publish src/WinProx.App -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -o publish/win-x64
  ```

Login: Host/IP des Proxmox-Servers, Port 8006, Benutzer `root`, Realm `pam`, Passwort.
Für die SSH-Shell wird bei `root@pam` das gleiche Passwort vorgeschlagen; alternativ ein Private-Key (Expander „SSH“ im Login).

## Architektur

```
src/WinProx.Core      Bibliothek ohne GUI
  Api/PveClient.cs        REST-Client für /api2/json (Ticket + CSRF, API-Token, 2FA, Zertifikat-Pinning)
  Services/ProxmoxService Typisierte Operationen – je Methode ein API-Endpunkt, Tasks liefern die UPID
  Ssh/SshService.cs       SSH.NET: Einzelbefehle und interaktive Shell, Host-Key-Pinning
  Models/                 Datenklassen der API-Antworten
src/WinProx.App       Avalonia-GUI (MVVM mit CommunityToolkit.Mvvm)
  ViewModels/             Session (Baum, Aufgaben, Auto-Refresh alle 5 s), Datacenter, Node, Guest, Storage, CreateGuest, SshConsole
  Views/                  XAML-Ansichten dazu
  Lab/                    Hyper-V-Testserver: Cloud-Init, VHD, Seed-ISO, Hyper-V-Skript, Ablaufsteuerung
tests/WinProx.LabTests Erzeugt Cloud-Init, Skripte, Seed-ISO und VHD zum Prüfen mit Linux-Werkzeugen
tests/WinProx.UiSmoke Rauchtest: GUI ohne Bildschirm gegen den Mock-Server, mit Screenshots
tools/mock-pve        Kleiner Proxmox-API-Simulator (Python) nur für Tests
```

Warum ein eigener REST-Client statt `Corsinvest.ProxmoxVE.Api`? Die Proxmox-API ist schlicht (Formular-POST, JSON mit `data`),
ein eigener Client hält Typen, Fehlermeldungen und Zertifikatsprüfung in der eigenen Hand. Corsinvest lässt sich bei Bedarf
hinter `ProxmoxService` einsetzen, ohne die GUI zu ändern.

Warum Avalonia statt WPF? Gleiche XAML-Denkweise wie WPF, läuft nativ unter Windows, lässt sich aber auch unter Linux bauen
und automatisch testen (Headless-Rauchtest).

## Tests

```bash
python3 tools/mock-pve/mock_pve.py 8006 &        # simulierter Proxmox-Server
dotnet run --project tests/WinProx.UiSmoke -- screens 8006
```

Der Rauchtest meldet sich an, öffnet alle Ansichten, lädt eine ISO per URL, erstellt eine VM, startet eine VM und prüft,
dass die richtigen API-Aufrufe beim Server ankommen.

## Noch nicht enthalten (nächste Schritte)

* Eingebettete noVNC-/xterm.js-Konsole im Fenster (jetzt: Browser)
* Firewall, HA, Ceph, SDN, Replikation, Pools
* Cluster erstellen/beitreten per Dialog (jetzt: `pvecm` in der SSH-Shell)
* Dialoge für einzelne Hardware-Typen (jetzt: generisches „Option setzen“)

---
(c) 2026 R.Hecker – kostenlos nutzbar, siehe Lizenzhinweis im Programm.
