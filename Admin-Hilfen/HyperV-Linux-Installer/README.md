# Hyper-V Linux-Installer

Windows-Tool (PowerShell + WPF-Oberfläche) für **Windows 11 Pro/Enterprise** und **Windows Server 2022 und neuer**.

## Start

Doppelklick auf **`Start-HyperV-Linux-Installer.cmd`**. Das Tool fordert selbst Administratorrechte an.

Die ausführliche Anleitung steht in **`Anleitung.pdf`** und im Tool im Reiter **„? Hilfe“** (oder oben rechts auf „? Hilfe“ klicken).

Wurde das Tool als ZIP weitergegeben: vor dem Entpacken Rechtsklick auf die ZIP → Eigenschaften → „Zulassen“ anhaken.

## Reiter

| Reiter | Funktion |
|---|---|
| **1. System & Hyper-V** | Prüft Windows-Version, Hyper-V, Virtualisierung im BIOS, OpenSSH-Client. Aktiviert/installiert Hyper-V (Win11: optionales Feature, Server: Rolle). Legt bei Bedarf einen externen Switch an. |
| **2. Neue Linux-VM** | Distribution wählen → ISO prüfen/herunterladen (immer die aktuellste, mit SHA256-Prüfung, in `ISO\`) → Hyper-V-Einstellungen mit Vorschlägen → Benutzer/Passwort → SSH-Optionen → **VM erstellen und Linux installieren**. |
| **3. VMs, SSH & Updates** | Liste aller VMs, Start/Stop, Hyper-V-Konsole, **SSH-Login im Admin-Terminal mit einem Klick**, **Linux-Desktop per Remote-Desktop (RDP) öffnen**, IP ermitteln, „Jetzt updaten“, Auto-Updates in der VM einrichten, Windows-Aufgabe für regelmäßige Updates aller VMs, manuell installierte VMs registrieren und SSH-Schlüssel übertragen. |
| **4. Pakete** | 41 Pakete von „Muss“ (Fail2ban, Firewall, Auto-Updates …) bis „Nice to have“, jeweils mit Erklärung. Haken setzen = installieren, Haken entfernen = deinstallieren. Status wird per SSH abgefragt. |
| **5. SSH-Befehle** | 53 gängige SSH- und Linux-Befehle mit Erklärung und sinnvollen Parametern, durchsuchbar, mit Kopier-Button. |

## Distributionen

| Distribution | Installation |
|---|---|
| Ubuntu Server LTS | automatisch (autoinstall / cloud-init) |
| Ubuntu Desktop LTS, Kubuntu LTS, „Kubuntu Server“ | automatisch (Server-ISO + Desktop-Pakete) |
| Ubuntu Desktop / Kubuntu Original-ISO | manuell |
| Debian Stable (Server, GNOME, KDE) | automatisch (Preseed) |
| Kali Linux (Xfce, KDE) | automatisch (Preseed) |
| Fedora Server, Workstation, KDE | automatisch (Kickstart) |
| Rocky Linux, AlmaLinux | automatisch (Kickstart) |
| Linux Mint, openSUSE Tumbleweed | manuell |

**Wie die Automatik funktioniert:** Das Tool erzeugt ein kleines zweites DVD-Image (`seeds\`) mit der Antwortdatei (Label `CIDATA` bzw. `OEMDRV`) und tippt über die virtuelle Hyper-V-Tastatur zwei Befehle ins Bootmenü. Danach läuft die Installation ohne Eingriff. Das Ende wird erkannt, sobald der Login per SSH-Schlüssel funktioniert. Danach werden die DVDs ausgeworfen und das Seed-Image gelöscht.

Falls die Tastatureingabe zu früh kommt (langsamer PC): **Boot-Wartezeit** erhöhen (Standard 12 s).

## Ordner

| Ordner/Datei | Inhalt |
|---|---|
| `ISO\` | heruntergeladene ISOs (+ `.sha256` Prüfsummen) |
| `keys\<VM>\` | SSH-Schlüssel je VM (nur für Administratoren lesbar), `known_hosts` |
| `seeds\` | temporäre Antwortdateien während der Installation |
| `logs\` | Tool- und Update-Protokolle |
| `vms.json` | vom Tool verwaltete VMs (Benutzer, Distribution, IP) |
| `settings.json` | zuletzt verwendete Einstellungen |

## Hinweise

- Das Passwort wird nur als SHA-512-Hash an den Installer übergeben und nirgends gespeichert.
- **„sudo ohne Passwort“** ist für die Windows-Update-Aufgabe nötig (sie läuft unbeaufsichtigt). Wer das nicht möchte, deaktiviert die Option und nutzt „Jetzt updaten“ (fragt das sudo-Passwort im Terminal).
- Kali wird ohne Secure Boot angelegt, alle anderen mit der Vorlage „Microsoft UEFI Certificate Authority“.
- Desktop-Varianten laden während der Installation 1–3 GB aus dem Internet und brauchen 20–60 Minuten.
- Auf Windows Server gibt es keinen „Default Switch“: im Reiter 1 einen externen Switch anlegen.
- Remote-Desktop: Die VM bekommt xrdp, der Desktop öffnet sich in der Windows-Remotedesktopverbindung. GNOME läuft nur unter Wayland und lässt sich so nicht übertragen. Darum bekommen GNOME-VMs für RDP eine Xfce-Sitzung, KDE läuft als X11-Sitzung.
- Manuell installierte VMs: Installation in der Konsole durchführen, `openssh-server` installieren, dann im Reiter 3 registrieren und „SSH-Schlüssel erzeugen + übertragen“ klicken.

## Lizenz

Das Tool darf frei kopiert und weitergegeben werden, aber nur unverändert. Die Nutzung erfolgt auf eigene Gefahr und ohne Haftung. Die vollständigen Bedingungen stehen in [LIZENZ.txt](LIZENZ.txt).

---
Version 1.0 · © R.Hecker
