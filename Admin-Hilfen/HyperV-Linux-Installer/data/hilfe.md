# Hyper-V Linux-Installer – Anleitung

## 1. Überblick

Der Hyper-V Linux-Installer erstellt Linux-VMs unter Hyper-V und installiert sie weitgehend automatisch. Danach verwaltest du sie aus einer Oberfläche: Mit einem Klick meldest du dich per SSH an, du hältst die VMs aktuell und installierst Zusatzpakete.

Das Tool kann:

- prüfen, ob Hyper-V installiert ist, und es bei Bedarf aktivieren (Windows 11) bzw. installieren (Windows Server),
- gängige Linux-Distributionen in der jeweils aktuellsten Version herunterladen, inklusive SHA256-Prüfung,
- die VM mit sinnvollen, zur Distribution passenden Hyper-V-Einstellungen anlegen,
- Benutzer, Passwort, Sprache, Tastatur und SSH automatisch einrichten,
- sich per SSH-Schlüssel ohne Passwort in einem Admin-Terminal anmelden,
- Updates sofort, automatisch in der VM oder zeitgesteuert per Windows-Aufgabe ausführen,
- Pakete von „Muss“ bis „Nice to have“ per Checkbox installieren und deinstallieren,
- eine Referenz der wichtigsten SSH- und Linux-Befehle anzeigen.

## 2. Voraussetzungen

- Windows 11 Pro, Enterprise oder Education. Windows 11 Home enthält kein Hyper-V.
- Oder Windows Server 2022 bzw. neuer.
- Ein Prozessor mit Virtualisierung (Intel VT-x oder AMD-V), die im BIOS/UEFI eingeschaltet ist.
- Mindestens 8 GB RAM im Host, für Desktop-VMs besser 16 GB.
- Freier Speicherplatz: etwa 3–6 GB pro ISO und 32–80 GB pro VM.
- Eine Internetverbindung für den ISO-Download und die Pakete während der Installation.
- Administratorrechte. Das Tool fordert sie beim Start selbst an.
- Den OpenSSH-Client von Windows (ist meist vorhanden und lässt sich sonst im Tool installieren).

## 3. Start

1. Öffne den Ordner „HyperV-Linux-Installer“.
2. Doppelklicke „Start-HyperV-Linux-Installer.cmd“.
3. Bestätige die Windows-Abfrage der Benutzerkontensteuerung mit „Ja“.

Das Fenster öffnet sich mit fünf Arbeitsreitern und dem Reiter „Hilfe“. Ist Hyper-V noch nicht aktiv, startet das Tool im Reiter „1. System & Hyper-V“.

Tipp: Falls Windows die Ausführung von Skripten blockiert, klicke mit der rechten Maustaste auf die ZIP-Datei, wähle „Eigenschaften“ und setze den Haken bei „Zulassen“, bevor du sie entpackst.

## 4. Reiter 1: System & Hyper-V

Der Bereich „Systemprüfung“ zeigt:

- Windows-Version, Build und Edition,
- den Zustand von Hyper-V (installiert, nicht installiert, Neustart erforderlich),
- ob der Hypervisor läuft und die Virtualisierung im BIOS aktiv ist,
- die Anzahl der Prozessoren und den Arbeitsspeicher des Hosts,
- ob der OpenSSH-Client vorhanden ist.

Schaltflächen:

- „Erneut prüfen“ wiederholt die Prüfung.
- „Hyper-V aktivieren / installieren“: unter Windows 11 wird das optionale Feature „Microsoft-Hyper-V-All“ aktiviert, unter Windows Server die Rolle „Hyper-V“ samt Verwaltungstools installiert. Danach ist ein Neustart nötig.
- „OpenSSH-Client installieren“ installiert die Windows-Funktion „OpenSSH.Client“.
- „Hyper-V-Manager öffnen“ startet die Microsoft-Verwaltungskonsole.
- „Tool-Ordner öffnen“ öffnet den Programmordner im Explorer.

### Virtuelle Switches

Eine VM braucht einen virtuellen Switch, um ins Netzwerk zu kommen.

- Windows 11 bringt den „Default Switch“ mit. Die VMs bekommen darüber automatisch eine Adresse, haben Internet und sind vom PC aus erreichbar. Für den Anfang ist das die beste Wahl.
- Windows Server hat keinen „Default Switch“. Wähle dort die Netzwerkkarte, vergib einen Namen und klicke „Externen Switch anlegen“. Die VMs hängen dann direkt in deinem LAN und bekommen ihre Adresse von deinem Router.

Achtung: Beim Anlegen eines externen Switches ist die Netzwerkverbindung des Hosts für einige Sekunden unterbrochen. Über eine Remotedesktop-Verbindung solltest du das deshalb nicht machen.

## 5. Reiter 2: Neue Linux-VM

### Schritt 1: Distribution wählen

Links stehen die Distributionen, gruppiert nach Familie. Unten erscheint eine Beschreibung. Varianten mit dem Zusatz „(manuell)“ werden nicht automatisch installiert (siehe Kapitel 13).

| Distribution | Installation | Empfehlung |
| Ubuntu Server LTS | automatisch | Server, Docker, Einstieg |
| Ubuntu Desktop LTS (GNOME) | automatisch | Linux-Desktop |
| Kubuntu LTS (KDE Plasma) | automatisch | Desktop mit Windows-ähnlicher Bedienung |
| Kubuntu Server | automatisch | Ubuntu Server mit schlankem KDE |
| Debian Stable (Server/GNOME/KDE) | automatisch | sehr stabile Server |
| Kali Linux (Xfce/KDE) | automatisch | Sicherheitstests, Pentesting |
| Fedora Server/Workstation/KDE | automatisch | aktuelle Software |
| Rocky Linux / AlmaLinux | automatisch | RHEL-kompatible Server |
| Linux Mint, openSUSE Tumbleweed | manuell | Desktop |

Hinweis zu Ubuntu Desktop und Kubuntu: Für die automatische Installation nutzt das Tool die Server-ISO und installiert das Desktop-Paket dazu (ubuntu-desktop bzw. kubuntu-desktop). Das Ergebnis entspricht der Desktop-ISO. Wer die Original-ISO möchte, wählt „Ubuntu Desktop (Original-ISO, manuell)“.

### Schritt 2: ISO prüfen und herunterladen

- Beim Auswählen zeigt das Tool, ob schon eine passende ISO im Ordner „ISO“ liegt.
- „Online auf neueste Version prüfen“ fragt beim Hersteller die aktuellste Version ab und vergleicht sie mit der lokalen Datei.
- „Jetzt herunterladen“ lädt die ISO in einem eigenen Fenster herunter. Abgebrochene Downloads werden fortgesetzt. Danach wird die SHA256-Prüfsumme kontrolliert. Ist sie falsch, wird die Datei gelöscht.
- „Eigene ISO wählen…“ verwendet eine beliebige ISO-Datei, z. B. eine ältere Version oder eine Datei vom USB-Stick.

Du musst nicht vorher herunterladen: Fehlt die ISO beim Erstellen der VM, lädt das Tool sie automatisch.

Quellen: releases.ubuntu.com, cdimage.ubuntu.com, cdimage.debian.org, cdimage.kali.org, fedoraproject.org, download.rockylinux.org, repo.almalinux.org, mirrors.edge.kernel.org (Linux Mint) und download.opensuse.org.

### Schritt 3: Hyper-V-Einstellungen

Die Felder werden passend zur Distribution vorbelegt. Du kannst alles ändern.

- VM-Name: Name in Hyper-V, z. B. „ubuntuserver-01“.
- Hostname: Rechnername in Linux, nur Kleinbuchstaben, Ziffern und Minus.
- Arbeitsspeicher: Server 2048 MB, Desktops und Kali 4096 MB. Mehr ist schneller, fehlt aber dem Host.
- Dynamischer Arbeitsspeicher: Hyper-V vergibt RAM nach Bedarf (Minimum 512 MB, Maximum doppelter Startwert). Für Installationen ist „aus“ stabiler.
- Virtuelle Prozessoren: Server 2, Desktops 4. Mehr als die Hälfte der Host-Kerne bringt selten etwas.
- Festplatte: wird als dynamisch wachsende VHDX angelegt und belegt anfangs nur wenig Platz.
- Virtueller Switch: siehe Kapitel 4.
- Boot-Wartezeit: Sekunden bis das Tool die Befehle ins Bootmenü tippt (Standard 12). Auf langsamen Rechnern auf 20–30 erhöhen.
- VM-Speicherort: Ordner für VM und Festplatte. Standard ist der Hyper-V-Standardpfad.
- Generation 2 (UEFI) wird immer verwendet.
- Secure Boot ist mit der Vorlage „Microsoft UEFI Certificate Authority“ aktiv. Nur Kali wird ohne Secure Boot angelegt.
- Automatische Prüfpunkte aus: verhindert, dass Hyper-V bei jedem Start einen Snapshot anlegt.

### Schritt 4: Sprache und Region

Sprache (z. B. de_DE.UTF-8), Tastaturlayout (de, ch, us …) und Zeitzone (z. B. Europe/Berlin). Die Werte werden für die nächste VM gespeichert.

### Schritt 5: Benutzerkonto

- Benutzername: mit Kleinbuchstaben beginnen, nur a–z, 0–9, „-“ und „_“. Reservierte Namen wie root, admin oder sudo sind gesperrt.
- Passwort: zweimal eingeben. Mindestens 8 Zeichen werden empfohlen.

Das Passwort wird nur als SHA-512-Hash an den Installer übergeben und nirgends im Klartext gespeichert. Der Benutzer bekommt sudo-Rechte, root wird gesperrt.

### Schritt 6: SSH und Automatisierung

- SSH-Server installieren: nötig für alle Fernfunktionen des Tools.
- SSH-Schlüssel erzeugen und hinterlegen: Das Tool erzeugt ein Ed25519-Schlüsselpaar nur für diese VM (Ordner keys). Danach klappt die Anmeldung ohne Passwort.
- sudo ohne Passwort: Der Benutzer darf sudo ohne Passworteingabe nutzen. Das ist nötig für die zeitgesteuerten Updates per Windows-Aufgabe. Ohne diese Option fragt „Jetzt updaten“ das Passwort im Terminal ab.
- Automatische Sicherheitsupdates: richtet unattended-upgrades (Debian, Ubuntu, Kali) bzw. dnf-automatic (Fedora, Rocky, Alma) ein.
- Remote-Desktop (xrdp) einrichten: Bei Desktop-Distributionen ist die Option vorausgewählt. Den Linux-Desktop öffnest du danach im Reiter 3 mit „Desktop öffnen (RDP)“ und brauchst das Hyper-V-Fenster nicht mehr. Details stehen in Kapitel 8.
- Hyper-V-Konsole öffnen: zeigt dir den Bildschirm der VM während der Installation.
- Nach der Installation automatisch anmelden: öffnet am Ende ein SSH-Terminal.

### Schritt 7: VM erstellen

Klicke „VM erstellen und Linux installieren“. Ein eigenes Fenster zeigt den Fortschritt in sechs Schritten:

1. ISO bereitstellen (vorhandene verwenden oder herunterladen),
2. SSH-Schlüssel erzeugen,
3. Antwortdatei erzeugen (kleines zweites DVD-Image),
4. VM anlegen,
5. VM starten und die Boot-Befehle eintippen,
6. warten, bis die Anmeldung per SSH funktioniert.

Dauer: Server etwa 10–20 Minuten, Desktops 20–60 Minuten, weil während der Installation 1–3 GB aus dem Internet geladen werden. Du kannst das Tool währenddessen weiter benutzen und auch mehrere VMs gleichzeitig installieren.

Am Ende wirft das Tool die DVDs aus, löscht die Antwortdatei und trägt die VM mit IP-Adresse in die Liste ein.

## 6. So funktioniert die automatische Installation

Für jede Distribution erzeugt das Tool eine Antwortdatei, die alle Fragen des Installers beantwortet:

- Ubuntu: autoinstall (cloud-init) auf einem Medium mit dem Namen CIDATA,
- Debian und Kali: Preseed, das als zusätzliche initrd geladen wird,
- Fedora, Rocky und Alma: Kickstart auf einem Medium mit dem Namen OEMDRV, das der Installer von selbst findet.

Damit Ubuntu, Debian und Kali die Datei nutzen, tippt das Tool über die virtuelle Hyper-V-Tastatur im Bootmenü „c“ und danach zwei Befehle ein. Bei Fedora, Rocky und Alma wählt es nur den Menüpunkt „Install“.

Die Festplatte steht in der Bootreihenfolge an erster Stelle. Solange sie leer ist, startet die VM von der DVD. Nach der Installation startet sie automatisch von der Festplatte.

## 7. Besonderheiten der einzelnen Distributionen

Jede Distribution hat einen eigenen Installer und verhält sich bei der Installation anders. Dieses Kapitel fasst die Unterschiede zusammen. Die Zeiten gelten für eine normale DSL- oder Glasfaserleitung.

| Distribution | Installer / Antwortdatei | Typische Dauer |
| Ubuntu Server | Subiquity / autoinstall (cloud-init) | 8–15 Minuten |
| Ubuntu Desktop, Kubuntu | Subiquity / autoinstall + Desktop-Paket | 20–40 Minuten |
| Debian | Debian-Installer / Preseed | 10–30 Minuten |
| Kali Linux | Debian-Installer / Preseed | 30–60 Minuten |
| Fedora | Anaconda / Kickstart | 15–40 Minuten |
| Rocky Linux, AlmaLinux | Anaconda / Kickstart | 10–20 Minuten |
| Linux Mint, openSUSE | manuell | 15–30 Minuten |

### Ubuntu Server, Ubuntu Desktop, Kubuntu

- Das Tool nutzt immer die Server-ISO der aktuellen LTS-Version. Für Desktop und Kubuntu installiert es zusätzlich ubuntu-desktop bzw. kubuntu-desktop. Dabei werden 1–3 GB aus dem Internet geladen.
- Die Antwortdatei liegt auf dem Seed-Laufwerk CIDATA. Ubuntu liest sie während der ganzen Installation, deshalb bleibt die Seed-DVD bis zum Ende eingelegt.
- Benutzer und SSH-Schlüssel legt Ubuntu erst beim ersten Start an (cloud-init). Kurz nach dem Neustart erscheinen in der Konsole Meldungen von cloud-init. Das ist normal.
- Bei Desktop-Varianten stellt das Tool das Netzwerk auf den NetworkManager um, damit der Desktop das Netz anzeigt und verwalten kann.
- Kommt die Frage „Continue with autoinstall? (yes/no)“, war die Tastatureingabe zu spät. „yes“ eintippen genügt, und beim nächsten Mal die Boot-Wartezeit erhöhen.
- Kubuntu Server gibt es offiziell nicht. Das Tool installiert Ubuntu Server mit schlankem KDE (kde-plasma-desktop).

### Debian

- Das Tool verwendet die kleine Netinst-ISO. Fast alle Pakete kommen aktuell aus dem Internet (deb.debian.org).
- Die Antwortdatei (Preseed) wird direkt in die Installer-Ramdisk geladen. Danach wirft das Tool die Seed-DVD nach etwa 25 Sekunden aus, damit der Installer nicht über das zweite Laufwerk stolpert.
- Die Paketquellen contrib und non-free-firmware werden aktiviert, die Sicherheitsupdates (security.debian.org) ebenfalls.
- Die Installations-DVD wird am Ende aus den Paketquellen entfernt, damit apt später nicht nach einer CD fragt.
- Varianten: Server (ohne Oberfläche), GNOME oder KDE Plasma.

### Kali Linux

- Das Tool verwendet die große Installer-ISO (ca. 4,5 GB). Kali ist ein Rolling Release: Die Pakete kommen aus dem Kali-Archiv (http.kali.org) in der jeweils neuesten Version.
- Secure Boot ist ausgeschaltet.
- Kali hat keine Paketquelle unter security.debian.org. Das Tool schaltet diese Abfrage ab und trägt die vollständige Kali-Quelle ein (main, contrib, non-free, non-free-firmware). Ohne contrib und non-free lassen sich viele Werkzeuge nicht installieren, z. B. Metasploit.
- Der Installer richtet zuerst nur den Desktop (Xfce oder KDE) und das Grundsystem ein. Die Kali-Werkzeuge (kali-linux-default, mehrere GB) installiert das Tool ganz am Ende. Der Fortschrittsbalken steht dabei lange bei „Ausführen von preseed …“. Das ist normal.
- Weil Kali Rolling ist, sind Pakete manchmal für kurze Zeit nicht installierbar. Dann versucht das Tool kali-tools-top10. Klappt auch das nicht, wird die Installation trotzdem fertig, und du holst die Werkzeuge später nach:

    sudo apt update && sudo apt install -y kali-linux-default

- Fortschritt ansehen: In der VM-Konsole mit Alt+F2 eine Shell öffnen und „tail -f /target/root/hvl-post.log“ eingeben. Mit Alt+F1 geht es zurück zum Installer.

### Fedora (Server, Workstation, KDE)

- Das Tool verwendet die Netinst-ISO von Fedora Server. Alle Pakete kommen aus dem Internet. Workstation und KDE werden über die passende Paketgruppe installiert.
- Die Antwortdatei (Kickstart) liegt auf einem Laufwerk mit dem Namen OEMDRV. Der Installer findet sie von selbst. Das Tool wählt im Bootmenü nur „Install“ und überspringt so die langsame Medienprüfung.
- Fedora verwendet Btrfs als Dateisystem und SELinux im Modus „enforcing“.
- Der Benutzer ist Mitglied der Gruppe wheel und darf damit sudo verwenden. root ist gesperrt.
- Die Firewall (firewalld) ist aktiv, SSH ist freigegeben.

### Rocky Linux und AlmaLinux

- Beide sind kompatibel zu Red Hat Enterprise Linux (RHEL). Das Tool verwendet die Minimal-ISO und installiert das Grundsystem ohne Oberfläche.
- Die Hyper-V-Gastdienste werden nach der Installation aus dem Internet nachinstalliert, weil sie nicht auf der Minimal-ISO liegen.
- Viele Zusatzprogramme (z. B. htop, btop, Fail2ban) liegen in EPEL. Der Reiter „Pakete“ aktiviert EPEL und CRB automatisch, wenn du so ein Paket auswählst.
- Docker ist nicht in den Standardquellen. Nimm stattdessen Podman, es ist kompatibel.
- Updates: dnf-automatic installiert Sicherheitsupdates selbstständig.

### Linux Mint und openSUSE Tumbleweed

- Für beide gibt es keine automatische Installation. Das Tool lädt die ISO, legt die VM an und öffnet die Konsole. Die Installation klickst du selbst durch (siehe Kapitel 13).
- Linux Mint basiert auf Ubuntu. Nach der Installation „sudo apt install openssh-server“ ausführen.
- openSUSE Tumbleweed ist ein Rolling Release. SSH aktivierst du mit „sudo zypper install openssh“ und „sudo systemctl enable --now sshd“. Updates laufen mit „sudo zypper dup“.

### Was bei allen gleich ist

- Generation 2 (UEFI), Festplatte als dynamische VHDX, Sprache, Tastatur und Zeitzone aus deiner Auswahl.
- Ein Benutzer mit sudo-Rechten, root gesperrt, SSH-Schlüssel hinterlegt.
- Die Installer schreiben ihre eigenen Protokolle in UTC. Im fertigen System gilt die gewählte Zeitzone.
- Nach der Installation wirft das Tool alle DVDs aus, löscht das Seed-Image, schließt die Konsole und meldet „Fertig“ mit der IP-Adresse.

## 8. Reiter 3: VMs, SSH & Updates

Die Tabelle zeigt alle Hyper-V-VMs mit Zustand, Distribution, Benutzer, IP-Adresse und ob ein SSH-Schlüssel vorhanden ist. Markiere eine VM und nutze die Schaltflächen:

- Liste aktualisieren: liest VMs und IP-Adressen neu ein.
- Starten / Herunterfahren: schaltet die VM ein bzw. fährt sie sauber herunter.
- Hyper-V-Konsole: öffnet den Bildschirm der VM (vmconnect).
- SSH-Login (Admin-Terminal): öffnet ein neues Terminal mit Administratorrechten und meldet dich per SSH an. Ist ein Schlüssel hinterlegt, ohne Passwort.
- Desktop öffnen (RDP): öffnet den grafischen Linux-Desktop in der Windows-Remotedesktopverbindung. Mit „Vollbild“ startet sie im Vollbildmodus.
- RDP einrichten: installiert den Remote-Desktop-Server xrdp nachträglich in der markierten VM.
- IP ermitteln: fragt die aktuelle IP-Adresse über die Hyper-V-Gastdienste ab.
- Jetzt updaten: führt im Terminal ein vollständiges Update aus (apt full-upgrade, dnf upgrade bzw. zypper dup) und zeigt an, ob ein Neustart nötig ist.
- Auto-Updates in VM einrichten: richtet unattended-upgrades bzw. dnf-automatic nachträglich ein.
- Host-Key zurücksetzen: löscht den gespeicherten Fingerabdruck der VM. Nötig, wenn eine VM mit derselben IP neu installiert wurde und SSH eine Warnung zeigt.
- Aus Tool-Liste entfernen: entfernt die VM nur aus dem Tool. Die VM selbst bleibt in Hyper-V erhalten.

### Linux-Desktop per Remote-Desktop (RDP)

Für reine Server reicht SSH. Für VMs mit grafischer Oberfläche öffnet das Tool den Desktop über die Windows-Remotedesktopverbindung (mstsc). Das Hyper-V-Fenster brauchst du dafür nicht. Du bekommst eine freie Fenstergröße, die sich beim Ziehen anpasst, und eine gemeinsame Zwischenablage zwischen Windows und Linux.

So funktioniert es:

1. In der VM läuft der Remote-Desktop-Server xrdp auf Port 3389. Ihn richtet die Option „Remote-Desktop (xrdp) einrichten“ bei der Installation ein. Bei bestehenden VMs übernimmt das der Button „RDP einrichten“.
2. Markiere die laufende VM und klicke „Desktop öffnen (RDP)“. Das Tool legt im Ordner „rdp“ eine Verbindungsdatei an und startet damit die Remotedesktopverbindung.
3. Es erscheint die Anmeldemaske von xrdp. Der Benutzername ist schon eingetragen. Gib das Linux-Passwort ein und lass „Session“ auf „Xorg“ stehen.

Ist in der VM noch kein xrdp erreichbar, bietet das Tool an, es sofort einzurichten.

Wie du mit dem Desktop selbst arbeitest, also Menüs, Terminal, Einstellungen und Tastenkürzel, steht in Kapitel 9.

Welche Oberfläche du per RDP bekommst:

| Desktop in der VM | Sitzung per RDP |
| Xfce (Kali, Debian/Fedora mit Xfce) | Xfce, wie in der VM |
| KDE Plasma (Kubuntu, Kali KDE, Debian KDE, Fedora KDE) | KDE Plasma als X11-Sitzung. Fehlt diese Sitzung, wird sie nachinstalliert, und wenn das nicht geht, wird Xfce installiert. |
| Cinnamon (Linux Mint) | Cinnamon |
| GNOME (Ubuntu Desktop, Debian GNOME, Fedora Workstation) | Xfce. Aktuelles GNOME läuft nur noch unter Wayland, und das kann xrdp nicht übertragen. Darum installiert das Tool Xfce zusätzlich. Im Hyper-V-Fenster bleibt GNOME erhalten. |
| Server ohne Desktop | Xfce wird auf Wunsch nachinstalliert. |

Gut zu wissen:

- Derselbe Benutzer kann nicht gleichzeitig im Hyper-V-Fenster und per RDP angemeldet sein. Melde dich im Hyper-V-Fenster ab, bevor du RDP nutzt.
- Die Verbindung ist verschlüsselt. Die Warnung zum Zertifikat ist abgeschaltet, weil xrdp ein selbst erzeugtes Zertifikat nutzt. Verwende RDP deshalb nur im eigenen Netz oder mit dem „Default Switch“.
- Ton und Laufwerke werden nicht übertragen, die Zwischenablage schon.
- Das Tool ersetzt die Datei /etc/xrdp/startwm.sh. Die Originalversion liegt als startwm.sh.hvl-orig daneben.
- Die Einrichtung öffnet Port 3389 in ufw bzw. firewalld, wenn eine Firewall aktiv ist.

### Automatische Updates per Windows-Aufgabe

Die Aufgabe „HyperV-Linux-Installer – Linux-VM-Updates“ läuft als SYSTEM in der Windows-Aufgabenplanung und aktualisiert alle registrierten VMs mit SSH-Schlüssel.

1. Wähle den Tag (täglich oder Wochentag) und die Uhrzeit.
2. Optional: „Ausgeschaltete VMs dafür starten“ startet ausgeschaltete VMs, aktualisiert sie und fährt sie danach wieder herunter.
3. Klicke „Aufgabe anlegen / ändern“.

„Jetzt alle VMs aktualisieren“ führt denselben Vorgang sofort aus. Die Protokolle liegen im Ordner „logs“. Voraussetzung ist „sudo ohne Passwort“ in der VM.

### VM registrieren / bearbeiten

Für VMs, die nicht mit dem Tool installiert wurden (z. B. Mint, openSUSE oder ältere VMs):

1. VM, Distribution, Linux-Benutzer und Hostname angeben und „Speichern“ klicken.
2. Die VM starten und die VM in der Tabelle markieren.
3. „SSH-Schlüssel erzeugen + übertragen“ klicken und einmal das Linux-Passwort eingeben.

Danach funktionieren SSH-Login, Updates und die Paketverwaltung wie bei automatisch installierten VMs.

## 9. Arbeiten mit dem Linux-Desktop

Dieses Kapitel erklärt, wie du mit dem grafischen Desktop arbeitest, den du über „Desktop öffnen (RDP)“ oder die Hyper-V-Konsole erreichst. Es geht um das Remote-Desktop-Fenster und die vier Desktop-Oberflächen der unterstützten Distributionen.

### RDP oder Hyper-V-Konsole?

| Merkmal | Desktop öffnen (RDP) | Hyper-V-Konsole |
| Fenstergröße | frei, passt sich beim Ziehen an | feste Auflösung |
| Zwischenablage Windows ↔ Linux | ja, für Text | nein, nur „Text eingeben“ aus dem Menü |
| Braucht Netzwerk und xrdp | ja | nein |
| Funktioniert beim Booten und bei Netzwerkproblemen | nein | ja, du siehst auch GRUB, Installer und Fehlermeldungen |
| Desktop | Xfce, KDE (X11) oder Cinnamon. GNOME-VMs bekommen Xfce. | der installierte Desktop, auch GNOME |

Faustregel: Zum Arbeiten nimmst du RDP. Die Hyper-V-Konsole brauchst du nur noch für die Installation und wenn die VM nicht mehr ins Netz kommt.

### Das Remote-Desktop-Fenster

- Anmelden: Im xrdp-Fenster steht dein Benutzername schon da. Gib das Linux-Passwort ein und lass „Session“ auf „Xorg“ stehen.
- Fenstergröße: Zieh das Fenster einfach größer oder kleiner, und der Linux-Desktop passt seine Auflösung an. Mit dem Haken „Vollbild“ im Reiter 3 startet die Verbindung im Vollbild.
- Vollbild ein und aus: Strg+Alt+Pause schaltet um. Im Vollbild erscheint oben eine Leiste, über die du das Fenster minimieren oder schließen kannst.
- Windows-Taste und Alt+Tab: Diese Tasten gehen nur im Vollbild an Linux. Im Fenstermodus bekommt sie Windows. Wenn du ein Linux-Kürzel mit der Windows-Taste brauchst, schalte deshalb ins Vollbild.
- Strg+Alt+Entf: Diese Kombination fängt Windows immer ab. In der Verbindung erreichst du sie mit Strg+Alt+Ende.
- Kopieren und Einfügen: Strg+C und Strg+V funktionieren zwischen Windows und Linux in beide Richtungen. Im Linux-Terminal kopierst du mit Strg+Umschalt+C und fügst mit Strg+Umschalt+V ein.
- Fenster schließen oder abmelden: Schließt du nur das RDP-Fenster, läuft die Sitzung in der VM weiter. Beim nächsten Verbinden bist du meist wieder dort, wo du aufgehört hast. Willst du die Sitzung wirklich beenden, meldest du dich im Linux-Menü ab.
- Tastatur: Das deutsche Layout kommt aus der Installation. Stimmen Sonderzeichen wie @ oder | nicht, stellst du das Layout in den Einstellungen der Oberfläche um (siehe unten).
- Ton, Drucker, Laufwerke: Sie werden nicht übertragen. Dateien tauschst du per scp oder sftp (siehe Reiter 5) oder über einen Netzwerkordner aus.

### Xfce (Kali Linux, RDP-Sitzung für GNOME-VMs und Server)

Xfce ist schlank und schnell und damit ideal für RDP.

- Menü bei Kali: oben links das Kali-Symbol, mit den Werkzeugen nach Kategorien („01 - Information Gathering“ usw.).
- Menü bei GNOME-VMs und Servern: „Anwendungen“ oben links.
- Im Menü kannst du sofort lostippen, um zu suchen.
- Terminal: Strg+Alt+T, oder das Terminal-Symbol in der Leiste.
- Dateimanager: Thunar. Er öffnet sich über das Ordner-Symbol oder im Menü unter „Dateimanager“.
- Einstellungen: Menü → Einstellungen → Einstellungsmanager.
- Tastaturlayout: Einstellungsmanager → Tastatur → Tastaturbelegung, zum Beispiel „Deutsch“.
- Aussehen: Einstellungsmanager → Erscheinungsbild für Design, Symbole und Schrift. Dort stellst du auch ein dunkles Design ein.
- Bildschirmsperre: Einstellungsmanager → Energieverwaltung und Bildschirmschoner. In einer VM ist es sinnvoll, beides abzuschalten.
- Software: Programme installierst du über das Terminal (sudo apt install …) oder bequem über Reiter 4 des Tools.
- Tastenkürzel: Strg+Alt+L sperrt den Bildschirm, Alt+F2 startet ein Programm per Name, Alt+F4 schließt das Fenster und Strg+Alt+Pfeil links/rechts wechselt die Arbeitsfläche.
- Abmelden: Menü → ganz unten „Abmelden“. Dort kannst du auch neu starten und herunterfahren.
- Hinweis für GNOME-VMs: Hier ist Xfce nur minimal installiert, also Terminal, Thunar und die Leiste. Deine GNOME-Programme wie Firefox, LibreOffice oder „Dateien“ stehen trotzdem im Menü und laufen auch unter Xfce.

### KDE Plasma (Kubuntu, Kali KDE, Debian KDE, Fedora KDE)

Plasma ist die umfangreichste Oberfläche. Die Leiste liegt unten, ähnlich wie bei Windows.

- Menü (Anwendungsstarter): unten links. Mit Tippen suchst du sofort Programme, Dateien und Einstellungen.
- KRunner: Alt+Leertaste oder Alt+F2 öffnet eine Suchzeile oben. Sie startet Programme, rechnet („=2*21“) und öffnet Dateien.
- Terminal: Konsole, mit Strg+Alt+T oder über das Menü. Weitere Tabs öffnest du mit Strg+Umschalt+T.
- Dateimanager: Dolphin. F4 blendet ein Terminal im aktuellen Ordner ein, und mit Strg+H zeigst du versteckte Dateien.
- Systemeinstellungen: im Menü unter „Systemeinstellungen“.
- Tastaturlayout: Systemeinstellungen → Tastatur → Belegungen.
- Hell oder dunkel: Systemeinstellungen → Globales Design.
- Bildschirmsperre: Systemeinstellungen → Bildschirmsperre. Dort kannst du sie für die VM abschalten.
- Software: Discover ist der grafische Software-Shop. In VMs ist er manchmal langsam, dann sind apt bzw. dnf oder Reiter 4 die schnellere Wahl. Update-Hinweise von Discover kannst du ignorieren, wenn die Updates über das Tool laufen.
- Tastenkürzel: Strg+Alt+L oder Windows+L sperrt den Bildschirm, Alt+F4 schließt das Fenster, Windows+Pfeiltasten schieben Fenster an den Rand (nur im Vollbild) und Strg+F1 bis F4 wechseln die Arbeitsfläche.
- Abmelden: Menü öffnen → unten rechts „Abmelden“. Dort kannst du auch neu starten und herunterfahren.
- Per RDP: Plasma läuft hier als X11-Sitzung. Animationen sind über RDP langsamer. Wenn es ruckelt, stellst du sie unter Systemeinstellungen → Allgemeines Verhalten → Animationsgeschwindigkeit auf „Sofort“.

### GNOME (Ubuntu Desktop, Debian GNOME, Fedora Workstation)

GNOME siehst du nur in der Hyper-V-Konsole. Per RDP bekommen diese VMs Xfce (siehe oben).

- Aktivitäten: Die Windows-Taste oder der Klick oben links zeigt alle Fenster und die Suche. Tippe einfach den Programmnamen.
- Ubuntu: Links ist ein Dock mit den Favoriten, ganz unten im Dock öffnest du alle Programme.
- Terminal bei Ubuntu: Strg+Alt+T.
- Terminal bei Fedora und Debian: „Terminal“ (Ptyxis oder GNOME Console) in der Suche.
- Dateimanager: „Dateien“ (Nautilus).
- Einstellungen: oben rechts auf das Systemmenü klicken und dann auf das Zahnrad. Unter „Tastatur“ stellst du das Layout ein.
- Software: „Software“ (GNOME Software bzw. App Center bei Ubuntu).
- Abmelden: Systemmenü oben rechts → Ausschalten-Symbol → „Abmelden“.

### Cinnamon (Linux Mint)

Cinnamon ist für Windows-Umsteiger gedacht: Menü unten links, Leiste unten, Uhr unten rechts.

- Terminal: Strg+Alt+T.
- Dateimanager: Nemo.
- Einstellungen: Menü → Systemeinstellungen. Unter Tastatur → Tastaturbelegungen stellst du das Layout ein.
- Software: Die Anwendungsverwaltung ist der Software-Shop.
- Updates: Die Aktualisierungsverwaltung ist das Update-Programm von Mint. Sie kann neben den Updates des Tools laufen, nötig ist sie aber nicht.
- Abmelden: Menü → rechts unten auf das Ausschalten-Symbol.

### Gemeinsame Tipps für alle Desktops

- Bildschirmsperre abschalten: In einer VM ist eine zweite Sperre neben Windows meist überflüssig. Wo du sie abschaltest, steht oben bei der jeweiligen Oberfläche.
- sudo im Desktop: Grafische Programme, die Administratorrechte brauchen, fragen nach deinem Linux-Passwort. Das gilt auch dann, wenn „sudo ohne Passwort“ aktiv ist, denn diese Abfrage kommt von polkit und nicht von sudo.
- Programme installieren: Am schnellsten geht es über Reiter 4 des Tools oder im Terminal mit „sudo apt install programm“ (Debian, Ubuntu, Kali, Mint) bzw. „sudo dnf install programm“ (Fedora, Rocky, Alma).
- Updates: Die Update-Funktionen des Tools (Reiter 3) aktualisieren auch alle Desktop-Programme. Update-Meldungen im Desktop brauchst du daher nicht zusätzlich zu beachten.
- Desktop hängt: Schließ das RDP-Fenster und verbinde dich neu. Hilft das nicht, meldest du dich per SSH-Login an und beendest die Sitzung mit „loginctl terminate-user BENUTZER“. Danach verbindest du dich neu.

## 10. Reiter 4: Pakete

Hier installierst du bewährte Zusatzprogramme und entfernst sie wieder. Installiert wird immer die aktuellste Version aus den offiziellen Paketquellen der Distribution.

1. Oben die VM wählen. Sie muss laufen und einen SSH-Schlüssel haben.
2. „Installierte Pakete abfragen“ klicken. Die Spalte „Status“ zeigt, was schon installiert ist.
3. Haken setzen, um ein Paket zu installieren. Haken bei einem installierten Paket entfernen, um es zu deinstallieren.
4. „Änderungen anwenden“ klicken. Ein Terminal zeigt den Ablauf.
5. Danach erneut „Installierte Pakete abfragen“ klicken.

Die Kategorien:

- 1 – Muss: OpenSSH-Server, Fail2ban, Firewall (UFW bzw. firewalld), automatische Sicherheitsupdates, Hyper-V-Gastdienste, sudo, curl/wget.
- 2 – Empfohlen: htop, Git, Vim/Nano, tmux, bash-completion, rsync, zip, DNS-Werkzeuge, net-tools, auditd, needrestart.
- 3 – Nützlich: btop, ncdu, tree, jq, Midnight Commander, nmap, tcpdump, iotop, Docker, Podman, Cockpit, Lynis, rkhunter, ClamAV.
- 4 – Nice to have: fastfetch, Glances, Zsh, fzf, ripgrep, bat, duf, Neovim, tldr.

„nicht verfügbar“ bedeutet, dass es das Paket für diese Distribution nicht in den Standardquellen gibt. Auf Rocky und Alma aktiviert das Tool bei Bedarf automatisch EPEL.

Einige Pakete werden nach der Installation gleich eingerichtet:

- Fail2ban: SSH-Schutz aktiv, Sperre 1 Stunde nach 5 Fehlversuchen in 10 Minuten.
- Firewall: SSH wird freigegeben, danach wird die Firewall eingeschaltet.
- Docker: Dienst wird gestartet, dein Benutzer kommt in die Gruppe „docker“ (neu anmelden).
- Cockpit: Weboberfläche unter https://IP-der-VM:9090, Port wird in der Firewall freigegeben.

Achtung: Wenn du den OpenSSH-Server deinstallierst, funktionieren die Fernfunktionen des Tools für diese VM nicht mehr.

## 11. Reiter 5: SSH-Befehle

Eine Sammlung der wichtigsten Befehle mit Erklärung und sinnvollen Parametern, in fünf Kategorien: SSH-Verbindung, Schlüssel & Konfiguration, Dateien übertragen, Linux in der SSH-Sitzung und Sicherheit.

- Über das Suchfeld filterst du nach Befehl, Beschreibung oder Parameter.
- Mit der Kategorie-Auswahl schränkst du die Liste ein.
- „Befehl kopieren“ legt den markierten Befehl in die Zwischenablage.

## 12. Ordner und Dateien

- Start-HyperV-Linux-Installer.cmd: Startdatei.
- HyperV-Linux-Installer.ps1: Oberfläche.
- Anleitung.pdf: diese Anleitung.
- LIZENZ.txt: Lizenz- und Nutzungsbedingungen.
- lib: Programmlogik (HvLinux.psm1), Installationsablauf (Worker.ps1), Update-Skript (Update-LinuxVMs.ps1).
- data: Distributionen, Pakete, SSH-Befehle und Hilfetext.
- ISO: heruntergeladene ISOs und Prüfsummen (wird beim ersten Start angelegt).
- keys: SSH-Schlüssel pro VM und die Datei known_hosts. Nur Administratoren dürfen sie lesen.
- seeds: temporäre Antwortdateien während einer Installation.
- logs: Protokolle des Tools und der Updates.
- rdp: Verbindungsdateien für den Remote-Desktop (wird bei Bedarf angelegt).
- vms.json: Liste der vom Tool verwalteten VMs.
- settings.json: zuletzt verwendete Einstellungen.

Zum Weitergeben reicht der Programmordner ohne ISO, keys, seeds, logs, vms.json und settings.json. Den Ordner „keys“ gibst du niemals weiter, denn er enthält die Zugangsschlüssel zu deinen VMs.

## 13. Manuelle Installation (Mint, openSUSE, Original-ISOs)

1. Distribution wählen und „VM erstellen und Linux installieren“ klicken.
2. Das Tool lädt die ISO, legt die VM an, startet sie und öffnet die Hyper-V-Konsole.
3. Installiere Linux wie gewohnt in der Konsole.
4. Installiere danach in der VM den SSH-Server, z. B. mit „sudo apt install openssh-server“ (Mint) oder „sudo zypper install openssh“ und „sudo systemctl enable --now sshd“ (openSUSE).
5. Im Reiter 3 die VM registrieren und „SSH-Schlüssel erzeugen + übertragen“ klicken.

Tipp: Wirf nach der Installation die ISO aus. Dazu im Hyper-V-Manager unter „Einstellungen“ beim DVD-Laufwerk „Keine“ wählen.

## 14. Fehlerbehebung

### Die Installation startet nicht automatisch, das Bootmenü bleibt stehen

Die Tastatureingabe kam zu früh. Lösche die VM im Hyper-V-Manager (die Festplattendatei ggf. von Hand) und erstelle sie mit einer höheren Boot-Wartezeit (20–30 s) neu. Bei Ubuntu kannst du alternativ in der Konsole den ersten Menüpunkt wählen und die Frage „Continue with autoinstall?“ mit „yes“ beantworten.

### Die VM bekommt keine IP-Adresse / das Tool findet die IP nicht

- Prüfe, ob die VM am richtigen Switch hängt.
- Bei einem externen Switch muss im LAN ein DHCP-Server laufen (meist der Router).
- Die Hyper-V-Gastdienste müssen installiert sein (Reiter 4, Paket „Hyper-V-Gastdienste“).
- Beim Default Switch hilft oft ein Neustart der VM.

### SSH meldet „REMOTE HOST IDENTIFICATION HAS CHANGED“

Die VM wurde neu installiert und hat einen neuen Schlüssel. Markiere sie im Reiter 3 und klicke „Host-Key zurücksetzen“.

### „Permission denied (publickey)“

Für diese VM ist kein passender Schlüssel hinterlegt. Klicke im Reiter 3 auf „SSH-Schlüssel erzeugen + übertragen“.

### Remote-Desktop: schwarzer Bildschirm oder Verbindung bricht sofort ab

- Meist ist derselbe Benutzer noch im Hyper-V-Fenster angemeldet. Dort abmelden oder die VM neu starten und dann erneut verbinden.
- Klicke noch einmal „RDP einrichten“ und lies im Fenster, welche Sitzung gewählt wurde.
- Fehlermeldungen findest du in der VM in ~/.xsession-errors und mit „sudo journalctl -u xrdp -u xrdp-sesman“.

### Das Update per Windows-Aufgabe schlägt fehl

In der VM ist „sudo ohne Passwort“ nicht aktiv. Entweder „Jetzt updaten“ verwenden oder in der VM einmalig ausführen (Benutzername anpassen):

    echo "robert ALL=(ALL) NOPASSWD:ALL" | sudo tee /etc/sudoers.d/90-robert

### Der Download bricht ab oder die Prüfsumme stimmt nicht

Einfach erneut starten, der Download wird fortgesetzt. Hinter einer Firewall oder einem Proxy kann es sein, dass einzelne Server gesperrt sind. Dann lädst du die ISO im Browser herunter und wählst sie mit „Eigene ISO wählen…“.

### Hyper-V lässt sich nicht aktivieren

Prüfe, ob die Virtualisierung im BIOS/UEFI eingeschaltet ist und keine Home-Edition läuft. Unter Windows 11 kannst du alternativ „Windows-Features aktivieren oder deaktivieren“ öffnen und „Hyper-V“ anhaken.

### Windows blockiert das Skript

Rechtsklick auf die ZIP-Datei → „Eigenschaften“ → „Zulassen“ anhaken → neu entpacken. Oder in PowerShell im Programmordner „Get-ChildItem -Recurse | Unblock-File“ ausführen.

## 15. Sicherheitshinweise

- Die SSH-Schlüssel im Ordner „keys“ sind so geschützt, dass nur Administratoren und SYSTEM sie lesen können. Gib diesen Ordner niemals weiter.
- „sudo ohne Passwort“ ist bequem, bedeutet aber: Wer den SSH-Schlüssel hat, ist root in der VM. Für Test- und Labor-VMs ist das in Ordnung, für produktive Server solltest du abwägen.
- Für VMs an einem externen Switch empfiehlt es sich, im Reiter 4 Fail2ban und die Firewall zu installieren und in /etc/ssh/sshd_config die Passwortanmeldung abzuschalten (PasswordAuthentication no).
- nmap, tcpdump und Kali-Werkzeuge nur in eigenen Netzen oder mit Erlaubnis verwenden.

## 16. Über

Hyper-V Linux-Installer, Version 1.0.

© R.Hecker

### Lizenz und Haftungsausschluss

Die vollständigen Bedingungen stehen in der Datei „LIZENZ.txt“ im Programmordner. Im Tool öffnest du sie oben über den Button „Lizenz“ oder im Reiter „? Hilfe“. Kurz gefasst:

- Das Tool darf kostenlos genutzt, kopiert und weitergegeben werden.
- Weitergegeben werden darf es nur unverändert und vollständig, also als Original-ZIP mit LIZENZ.txt und Copyright-Vermerk.
- Verändern, Bearbeiten und Verkaufen sind nicht erlaubt.
- Die Nutzung erfolgt auf eigene Gefahr. Der Autor übernimmt keine Gewährleistung und keine Haftung für Schäden, Datenverlust oder Folgen der Nutzung, soweit das Gesetz es zulässt.
- Die heruntergeladenen Linux-Distributionen und Pakete sind nicht Teil des Tools. Für sie gelten die Lizenzen ihrer Hersteller.
