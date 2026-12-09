# Erzeugt ServerAdmin-Anleitung.pdf  (python anleitung.py)
import os
from reportlab.lib import colors
from reportlab.lib.enums import TA_CENTER
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.units import cm
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import (BaseDocTemplate, CondPageBreak, Frame, Image, KeepTogether, PageBreak, PageTemplate,
                                Paragraph, Spacer, Table, TableStyle)
from reportlab.platypus.tableofcontents import TableOfContents

HERE = os.path.dirname(os.path.abspath(__file__))
IMG = os.path.join(HERE, 'bilder')
OUT = os.path.join(os.path.dirname(HERE), 'ServerAdmin-Anleitung.pdf')
VERSION = '2.3 (25.11.2026)'

F = r'C:\Windows\Fonts'
pdfmetrics.registerFont(TTFont('UI', os.path.join(F, 'segoeui.ttf')))
pdfmetrics.registerFont(TTFont('UI-B', os.path.join(F, 'segoeuib.ttf')))
pdfmetrics.registerFont(TTFont('UI-I', os.path.join(F, 'segoeuii.ttf')))
pdfmetrics.registerFont(TTFont('Mono', os.path.join(F, 'consola.ttf')))
pdfmetrics.registerFontFamily('UI', normal='UI', bold='UI-B', italic='UI-I', boldItalic='UI-B')

ACCENT = colors.HexColor('#1f4e79')
LIGHT = colors.HexColor('#eef3f8')
RED = colors.HexColor('#fdebe7')
GREY = colors.HexColor('#666666')

st = {
    'body': ParagraphStyle('body', fontName='UI', fontSize=10, leading=14.5, spaceAfter=6),
    'h1': ParagraphStyle('h1', fontName='UI-B', fontSize=18, leading=22, textColor=ACCENT, spaceBefore=6, spaceAfter=10),
    'h2': ParagraphStyle('h2', fontName='UI-B', fontSize=13, leading=17, textColor=ACCENT, spaceBefore=10, spaceAfter=5),
    'cap': ParagraphStyle('cap', fontName='UI-I', fontSize=8.5, leading=11, textColor=GREY, alignment=TA_CENTER, spaceAfter=10),
    'bul': ParagraphStyle('bul', fontName='UI', fontSize=10, leading=14, leftIndent=14, bulletIndent=4, spaceAfter=2),
    'code': ParagraphStyle('code', fontName='Mono', fontSize=8.8, leading=12, backColor=colors.HexColor('#f4f4f4'),
                           borderPadding=5, leftIndent=4, rightIndent=4, spaceBefore=4, spaceAfter=8),
    'cell': ParagraphStyle('cell', fontName='UI', fontSize=9, leading=12),
    'cellb': ParagraphStyle('cellb', fontName='UI-B', fontSize=9, leading=12, textColor=colors.white),
    'title': ParagraphStyle('title', fontName='UI-B', fontSize=30, leading=36, textColor=ACCENT, alignment=TA_CENTER),
    'sub': ParagraphStyle('sub', fontName='UI', fontSize=13, leading=18, textColor=GREY, alignment=TA_CENTER),
    'toc1': ParagraphStyle('toc1', fontName='UI', fontSize=10.5, leading=16, leftIndent=10),
    'toc2': ParagraphStyle('toc2', fontName='UI', fontSize=9.5, leading=13, leftIndent=28, textColor=GREY),
}


class Doc(BaseDocTemplate):
    def __init__(self, fn):
        super().__init__(fn, pagesize=A4, leftMargin=2 * cm, rightMargin=2 * cm, topMargin=2 * cm, bottomMargin=2 * cm,
                         title='ServerAdmin – Bedienungsanleitung', author='ServerAdmin', subject=f'Version {VERSION}')
        frame = Frame(self.leftMargin, self.bottomMargin, self.width, self.height, id='f')
        self.addPageTemplates([PageTemplate('p', [frame], onPage=self.deco)])

    def deco(self, c, doc):
        if doc.page == 1:
            return
        c.saveState()
        c.setFont('UI', 8); c.setFillColor(GREY)
        c.drawString(2 * cm, 1.2 * cm, f'ServerAdmin {VERSION} – Bedienungsanleitung')
        c.drawRightString(A4[0] - 2 * cm, 1.2 * cm, f'Seite {doc.page}')
        c.setStrokeColor(colors.HexColor('#cccccc')); c.line(2 * cm, 1.5 * cm, A4[0] - 2 * cm, 1.5 * cm)
        c.restoreState()

    def afterFlowable(self, fl):
        if isinstance(fl, Paragraph) and fl.style.name in ('h1', 'h2'):
            lvl = 0 if fl.style.name == 'h1' else 1
            key = f'k{id(fl)}'
            self.canv.bookmarkPage(key)
            self.canv.addOutlineEntry(fl.getPlainText(), key, level=lvl)
            self.notify('TOCEntry', (lvl, fl.getPlainText(), self.page, key))


S = []
P = lambda t: S.append(Paragraph(t, st['body']))


def H1(t):
    # Jedes Hauptkapitel beginnt auf einer neuen Seite (ausser dem ersten)
    if any(isinstance(x, Paragraph) and x.style.name == 'h1' for x in S):
        S.append(PageBreak())
    S.append(Paragraph(t, st['h1']))


def H2(t):
    # Unterueberschrift nicht allein am Seitenende: braucht unten noch Platz
    S.append(CondPageBreak(5 * cm))
    S.append(Paragraph(t, st['h2']))


CODE = lambda t: S.append(Paragraph(t.replace('\n', '<br/>').replace(' ', '&nbsp;'), st['code']))


def BUL(items):
    for i in items:
        S.append(Paragraph(i, st['bul'], bulletText='•'))
    S.append(Spacer(1, 4))


def TAB(rows, widths, head=True):
    data = [[Paragraph(str(c), st['cellb' if (head and r == 0) else 'cell']) for c in row] for r, row in enumerate(rows)]
    t = Table(data, colWidths=[w * cm for w in widths], repeatRows=1 if head else 0)
    style = [('GRID', (0, 0), (-1, -1), 0.4, colors.HexColor('#bbbbbb')), ('VALIGN', (0, 0), (-1, -1), 'TOP'),
             ('TOPPADDING', (0, 0), (-1, -1), 3), ('BOTTOMPADDING', (0, 0), (-1, -1), 3)]
    if head:
        style += [('BACKGROUND', (0, 0), (-1, 0), ACCENT)]
    for r in range(1 if head else 0, len(rows)):
        if r % 2 == 0:
            style.append(('BACKGROUND', (0, r), (-1, r), LIGHT))
    t.setStyle(TableStyle(style))
    S.append(t); S.append(Spacer(1, 8))


def BOX(text, color=LIGHT):
    t = Table([[Paragraph(text, st['body'])]], colWidths=[17 * cm])
    t.setStyle(TableStyle([('BACKGROUND', (0, 0), (-1, -1), color), ('BOX', (0, 0), (-1, -1), 0.5, colors.HexColor('#999999')),
                           ('LEFTPADDING', (0, 0), (-1, -1), 8), ('RIGHTPADDING', (0, 0), (-1, -1), 8),
                           ('TOPPADDING', (0, 0), (-1, -1), 6), ('BOTTOMPADDING', (0, 0), (-1, -1), 4)]))
    S.append(t); S.append(Spacer(1, 8))


def IMGS(name, caption, maxh=12.5):
    path = os.path.join(IMG, name)
    if not os.path.exists(path):
        return
    from PIL import Image as PI
    w, h = PI.open(path).size
    width = 17 * cm
    height = width * h / w
    if height > maxh * cm:
        height = maxh * cm; width = height * w / h
    im = Image(path, width=width, height=height)
    im.hAlign = 'CENTER'
    frame = Table([[im]], colWidths=[width + 4])
    frame.setStyle(TableStyle([('BOX', (0, 0), (-1, -1), 0.6, colors.HexColor('#999999')), ('LEFTPADDING', (0, 0), (-1, -1), 2),
                               ('RIGHTPADDING', (0, 0), (-1, -1), 2), ('TOPPADDING', (0, 0), (-1, -1), 2), ('BOTTOMPADDING', (0, 0), (-1, -1), 2)]))
    block = [frame, Spacer(1, 3), Paragraph(caption, st['cap'])]
    # Eine direkt davor stehende Ueberschrift mit ins Bild-Paket nehmen,
    # damit die Ueberschrift nie allein am Seitenende ohne ihr Bild steht.
    lead = []
    while S and (isinstance(S[-1], CondPageBreak) or (isinstance(S[-1], Paragraph) and S[-1].style.name in ('h1', 'h2'))):
        lead.insert(0, S.pop())
    S.append(KeepTogether(lead + block))


# ---------------------------------------------------------------- Titel
S.append(Spacer(1, 5 * cm))
S.append(Paragraph('ServerAdmin', st['title']))
S.append(Spacer(1, 10))
S.append(Paragraph('Bedienungsanleitung', st['sub']))
S.append(Spacer(1, 6))
S.append(Paragraph('Linux-Server per Mausklick verwalten – Docker, Mailcow, Nginx Proxy Manager, Webserver, Mail, Sperren und Auto-Sperre', st['sub']))
S.append(Spacer(1, 2 * cm))
IMGS('auswahl.png', 'Server-Auswahl beim Start', maxh=8)
S.append(Spacer(1, 1.5 * cm))
S.append(Paragraph(f'Version {VERSION}', st['sub']))
S.append(PageBreak())

toc = TableOfContents(); toc.levelStyles = [st['toc1'], st['toc2']]
S.append(Paragraph('Inhalt', st['h1'].clone('tochead')))
S.append(toc)
S.append(PageBreak())

# ---------------------------------------------------------------- 1
H1('1. Was ist ServerAdmin?')
P('ServerAdmin ist ein Windows-Programm, mit dem man einen oder mehrere Linux-Server bequem per Mausklick pflegt: '
  'Zustand prüfen, Updates finden und einspielen, Zertifikate und Mail kontrollieren, Docker-Container verwalten, '
  'neue Programme aus einem Katalog installieren und Angreifer dauerhaft aussperren – automatisch, wenn gewünscht.')
P('Das Programm verbindet sich per <b>SSH</b> mit dem Server. Es installiert dafür nichts dauerhaft auf dem Server – '
  'erst wenn man die Sperr-Funktionen nutzen möchte, richtet man diese einmalig mit einem Klick ein (siehe Kapitel 10).')
P('Beim Verbinden erkennt ServerAdmin selbst, was auf dem Server läuft (z. B. Docker, Mailcow, Nginx Proxy Manager, '
  'nginx, Apache, Postfix, Dovecot, fail2ban, nftables, Horde, ISPConfig). <b>Buttons, die auf diesem Server keinen Sinn '
  'ergeben, sind ausgegraut</b>; fährt man mit der Maus darüber, steht dort der Grund.')
H2('Die wichtigsten Grundregeln')
TAB([['Darstellung', 'Bedeutung'],
     ['Weißer Button', 'Liest nur – ändert nichts am Server.'],
     ['<b>Roter</b> (rosa) Button', 'Ändert etwas. Es kommt immer erst eine Rückfrage mit genauer Beschreibung.'],
     ['Grauer Button', 'Auf diesem Server nicht verfügbar (Maus darüber zeigt, was fehlt).'],
     ['„(sudo)“ / Terminal', 'Öffnet ein eigenes Fenster, in dem man ggf. das sudo-Passwort selbst eingibt. ServerAdmin speichert keine Passwörter.'],
     ['Schwarzes Feld unten', 'Ausgabe der letzten Aktion. Lässt sich kopieren oder speichern (Tab „Sonstiges“).']],
    [4.5, 12.5])

# ---------------------------------------------------------------- 2
H1('2. Voraussetzungen und Installation')
H2('Auf dem Windows-PC')
BUL(['Windows 10 oder 11',
     '<b>PowerShell 7</b> – Installation z. B. mit <font name="Mono">winget install Microsoft.PowerShell</font>',
     'Der in Windows eingebaute <b>OpenSSH-Client</b> (Befehl <font name="Mono">ssh</font> muss in der Eingabeaufforderung funktionieren)'])
H2('Auf dem Server')
BUL(['Linux mit bash, systemd und python3 (getestet mit Ubuntu 24.04 und 26.04)',
     'SSH-Zugang und ein Benutzer mit <b>sudo</b>-Rechten (oder root)',
     'Optional: Docker, Mailcow, Nginx Proxy Manager, fail2ban, nftables – ServerAdmin passt sich an'])
H2('Installation')
BUL(['ZIP-Datei entpacken, z. B. nach <font name="Mono">C:\\Tools\\ServerAdmin</font>.',
     'Doppelklick auf <b>„ServerAdmin starten.cmd“</b>. Das Programm startet ohne Konsolenfenster.',
     'Optional: Rechtsklick auf die .cmd-Datei → „Senden an“ → „Desktop (Verknüpfung erstellen)“.'])
TAB([['Datei', 'Zweck'],
     ['ServerAdmin.ps1', 'das Programm'],
     ['ServerAdmin starten.cmd', 'Start per Doppelklick'],
     ['collect.sh, attacks.py, autoban.sh', 'Log-Auswertung und Auto-Sperre (werden bei Bedarf auf den Server übertragen)'],
     ['traffic.py', 'Traffic-Collector für den Tab „Traffic“ (wird bei Bedarf auf den Server übertragen)'],
     ['servers.json', 'deine Serverliste (wird beim ersten „Neu…“ angelegt)'],
     ['catalog.json', 'Zwischenspeicher des App-Katalogs (wird automatisch geladen)'],
     ['README.md, ServerAdmin-Anleitung.pdf', 'Kurzbeschreibung und diese Anleitung']],
    [6, 11])

# ---------------------------------------------------------------- 3
H1('3. Erster Start: Server hinzufügen')
IMGS('auswahl.png', 'Bild 1 – Server-Auswahl. Mit „Neu…“ wird ein Server angelegt, Doppelklick verbindet.', maxh=8)
P('Beim Start erscheint die Server-Auswahl. Beim allerersten Mal ist die Liste leer.')
BUL(['<b>Neu…</b> anklicken und ausfüllen: Anzeigename, SSH-Alias (Kurzname, z. B. <font name="Mono">web1</font>), '
     'Host/IP, Benutzer, Port (meist 22), optional öffentliche IP und Notiz.',
     'Gibt es den Alias schon in <font name="Mono">~/.ssh/config</font>, wird er einfach benutzt.',
     'Ist er neu, legt ServerAdmin automatisch einen eigenen Schlüssel (<font name="Mono">~/.ssh/serveradmin_ed25519</font>) '
     'und den Eintrag in <font name="Mono">~/.ssh/config</font> an (vorher wird eine Sicherung der Datei erstellt).',
     'Danach fragt es, ob der Schlüssel auf den Server übertragen werden soll. In dem sich öffnenden Fenster gibt man '
     '<b>einmal</b> das Server-Passwort ein – danach geht alles ohne Passwort.',
     '<b>Verbindung testen</b> prüft den Zugang, <b>Verbinden</b> (oder Doppelklick) öffnet das Hauptfenster.'])
BOX('<b>Tipp:</b> Den Server wechseln kann man jederzeit im Hauptfenster unter <b>Sonstiges → „Server wechseln…“</b>.')

# ---------------------------------------------------------------- 4
H1('4. Das Hauptfenster')
IMGS('01-gesundheit.png', 'Bild 2 – Hauptfenster mit dem Gesundheitscheck, der beim Verbinden automatisch läuft')
BUL(['<b>Titelzeile:</b> Servername, SSH-Alias, IP und Betriebssystem.',
     '<b>Reiter (Tabs) oben:</b> die Funktionsbereiche – Gesundheit, Zertifikate &amp; Mail, Container, App-Katalog, '
     'Sicherheit, Sperren &amp; Whitelist, Angriffe, Software, Traffic, Sonstiges.',
     '<b>Ausgabe unten</b> (schwarz): Ergebnis der letzten Aktion. Der Trenner zwischen oben und unten stellt sich je '
     'Tab automatisch ein. Man kann ihn mit der Maus verschieben – das Tool merkt sich das pro Tab. '
     '<b>Doppelklick auf den Trenner</b> stellt die Automatik wieder her.',
     '<b>Statuszeile:</b> links der Fortschritt, rechts was erkannt wurde und ob sudo ohne Passwort möglich ist.'])
P('Beim Lesen der Ausgabe helfen die Kennzeichen am Zeilenanfang:')
TAB([['Zeichen', 'Bedeutung'], ['OK', 'alles in Ordnung'], ['!!', 'Problem oder Handlungsbedarf'],
     ['UPD', 'Update verfügbar'], ['NEU', 'neues Image geladen, Container läuft aber noch mit dem alten'],
     ['--', 'nicht prüfbar / optional'], ['??', 'Information fehlt (meist: nur mit sudo lesbar)']], [3, 14])

# ---------------------------------------------------------------- 5
H1('5. Tab „Gesundheit“')
TAB([['Button', 'Was passiert'],
     ['Gesundheitscheck', 'Laufzeit, Last, Speicher, Plattenplatz, ausstehende Updates, nötiger Neustart, fehlgeschlagene Dienste, '
      '<b>Dienste in einer Absturzschleife</b>, Container-Zustand, die fünf Prozesse mit der meisten CPU, bald ablaufende oder falsche Zertifikate.'],
     ['Programm-Updates prüfen', 'Vergleicht Mailcow-Version, alle Container-Images (ohne Download) und wichtige Pakete '
      '(nginx, Apache, Postfix, Dovecot, PHP, MariaDB, OpenSSH, Roundcube, Horde, ISPConfig) mit der neuesten Version. Warnt vor veralteten PHP-Versionen.'],
     ['System-Pakete anzeigen', 'Liste der aktualisierbaren Betriebssystem-Pakete und der letzten Update-Läufe.'],
     ['Ressourcen pro Container', 'CPU, RAM und Netzwerk je Container.'],
     ['System-Updates installieren', 'Öffnet ein Terminal mit apt/dnf-Update (sudo-Passwort ggf. dort eingeben).'],
     ['Webserver prüfen + neu laden', 'nginx -t bzw. apachectl configtest, danach Neuladen ohne Unterbrechung.'],
     ['Server neu starten', 'Neustart nach Rückfrage (alle Dienste sind 2–5 Minuten weg).']], [4.5, 12.5])
IMGS('02-updates.png', 'Bild 3 – „Programm-Updates prüfen“: Mailcow, Container-Images und installierte Programme')
BOX('<b>Updates einspielen:</b> Container-Images im Tab <b>Container → „Projekt aktualisieren“</b>, Mailcow im Tab '
    '<b>Zertifikate &amp; Mail → „Mailcow sichern + aktualisieren“</b>, Betriebssystem über <b>„System-Updates installieren“</b>.')

# ---------------------------------------------------------------- 6
H1('6. Tab „Zertifikate & Mail“')
IMGS('03-zertifikate.png', 'Bild 4 – Zertifikatsprüfung: Restlaufzeit je Hostname und Mail-Port')
TAB([['Button', 'Was passiert'],
     ['Zertifikate prüfen', 'Sammelt alle Hostnamen aus Nginx Proxy Manager, nginx, Apache und Mailcow und prüft, welches Zertifikat '
      'jeweils ausgeliefert wird (Tage bis Ablauf, passt es zum Namen). Dazu die Mail-Ports 993/995/465/587/25 und Erneuerungsfehler des NPM.'],
     ['Mail-Warteschlange', 'Wartende Mails (Mailcow, Postfix oder Exim).'],
     ['Zustellungen / Fehler', 'Gesendete, verzögerte und abgewiesene Mails sowie fehlgeschlagene Mail-Logins.'],
     ['Warteschlange erneut senden', 'Startet die Zustellung aller wartenden Mails sofort.'],
     ['DNS-Check Mail-Domain', 'Prüft für eine Domain MX, SPF, DKIM (mit Mailcow: Abgleich mit dem Schlüssel), DMARC, '
      'Autodiscover-/IMAP-/SMTP-SRV-Einträge, autoconfig und Reverse-DNS (PTR).'],
     ['Blacklist-Check (IP)', 'Prüft eine IP (voreingestellt der aktuelle Server) gegen die wichtigsten Spam-Blacklists '
      '(Spamhaus, Barracuda, SpamCop, SORBS, NiX Spam, PSBL, UCEPROTECT, CBL), zeigt Reverse-DNS und FCrDNS und bei einem '
      'Treffer den jeweiligen Delisting-Link. Praktisch, wenn ausgehende Mail abgewiesen wird.'],
     ['Mailcow sichern + aktualisieren', 'Komplette Mailcow-Sicherung nach /opt/backup, danach update.sh im Terminal. '
      '<i>Hinweis: update.sh muss manchmal zweimal laufen, wenn es sich zuerst selbst erneuert.</i>']], [4.5, 12.5])

# ---------------------------------------------------------------- 7
H1('7. Tab „Container“')
IMGS('04-container.png', 'Bild 5 – Container-Verwaltung mit Auswahlliste und Info-Ausgabe')
P('Oben links wählt man einen Container aus (<b>Liste laden</b> aktualisiert die Auswahl). Danach:')
BUL(['<b>Info</b> – Image, Status, Neustarts, Health, Netzwerke, veröffentlichte Ports',
     '<b>Logs</b> – die letzten 200 Zeilen',
     '<b>Neu starten / Stoppen / Starten</b> – mit Rückfrage',
     '<b>Projekt aktualisieren (pull + up)</b> – lädt die neuesten Images des ganzen Compose-Projekts, sichert vorher die '
     'compose-Datei und erstellt die Container neu. Läuft ein Container danach noch mit dem alten Image, wird er gezielt neu erstellt. '
     'Alte, ungenutzte Images werden aufgeräumt. (Mailcow bitte über den eigenen Button aktualisieren.)',
     '<b>Neuen Dienst bereitstellen…</b> – siehe unten'])
H2('Neuen Dienst bereitstellen')
IMGS('05-dienst-dialog.png', 'Bild 6 – Dialog „Neuen Dienst bereitstellen“ (hier vorausgefüllt aus dem App-Katalog)', maxh=11)
BUL(['<b>Name</b> – wird Ordner (<font name="Mono">/opt/docker/&lt;name&gt;</font>), Containername und Ziel im Proxy Manager.',
     '<b>Docker-Image</b> und <b>Web-Port im Container</b>.',
     '<b>Volumes</b> – je Zeile ein Pfad im Container (z. B. <font name="Mono">/config</font>); die Daten landen unter '
     '<font name="Mono">/opt/docker/&lt;name&gt;/data/…</font>. Erlaubt sind außerdem <font name="Mono">/etc/localtime</font> und '
     '<font name="Mono">/var/run/docker.sock</font> (das Tool warnt: entspricht root-Rechten).',
     '<b>Umgebungsvariablen</b> – KEY=Wert je Zeile.',
     '<b>Öffentliche Ports</b> – nur wenn wirklich nötig (Docker umgeht dabei die Firewall!).'])
P('Der Dienst kommt <b>ohne offene Ports</b> ins Netz des Nginx Proxy Managers. Nach der Installation zeigt die Ausgabe genau, '
  'was im Proxy Manager einzutragen ist (Forward Hostname, Port, Scheme, SSL).')
BOX('<b>Wichtig im Nginx Proxy Manager:</b> keine „Custom Location“ für <font name="Mono">/.well-known/acme-challenge</font> anlegen – '
    'der Proxy Manager macht das selbst, sonst geht der Host offline.', RED)

# ---------------------------------------------------------------- 8
H1('8. Tab „App-Katalog“')
IMGS('06-katalog.png', 'Bild 7 – App-Katalog mit Suche, Kategorien und Detailansicht')
P('Der Katalog enthält rund 870 Apps aus den öffentlich gepflegten <i>Portainer-Templates</i>. Er wird beim ersten Öffnen geladen '
  'und alle 7 Tage (oder per „Katalog aktualisieren“) erneuert.')
BUL(['<b>Suche</b>, <b>Kategorie</b> und <b>Art</b> (Einzel-Container, Stacks, Installiert) filtern die Liste.',
     'Rechts: Logo, Beschreibung, Image, Ports, Volumes, Variablen und Hinweise. <b>Projektseite</b> öffnet Docker Hub bzw. GitHub.',
     'Grün markierte Apps laufen bereits auf dem Server.',
     '<b>Einzel-Container</b> → Installieren öffnet den Dialog aus Kapitel 7, vorausgefüllt (Web-Port wird erkannt, Zeitzone auf Europe/Berlin).',
     '<b>Stacks</b> (mehrere Container, z. B. App + Datenbank) → das Tool lädt die compose-Datei, zeigt sie zum Prüfen und Anpassen '
     'an und legt eine <font name="Mono">.env</font> mit den Variablen an. Beim Installieren werden alle veröffentlichten Ports '
     'entfernt und die Web-Dienste ins Proxy-Netz gehängt.'])
BOX('<b>Vorsicht:</b> Die Vorlagen stammen aus einer Community-Sammlung und sind nicht immer fehlerfrei (z. B. fehlende Daten-Volumes). '
    'Die compose-Datei vor dem Installieren lesen, Passwörter in der .env immer ändern.', RED)

# ---------------------------------------------------------------- 9
H1('9. Tab „Sicherheit“')
IMGS('07-sicherheit.png', 'Bild 8 – Offene Ports: vom Server und von Docker veröffentlicht', maxh=10)
BUL(['<b>Offene Ports</b> – alle von außen erreichbaren Ports, getrennt nach Server und Docker. Von Docker veröffentlichte Ports umgehen die Firewall (ufw).',
     '<b>Anmeldungen / SSH-Versuche</b> – letzte Logins und eine Zusammenfassung der SSH-Versuche der letzten 24 Stunden.',
     '<b>Firewall ufw-Status</b> – im Terminal.',
     '<b>Meine öffentliche IP</b> – zum Eintragen in die Whitelist.'])

# ---------------------------------------------------------------- 10
H1('10. Tab „Sperren & Whitelist“')
IMGS('08-sperren.png', 'Bild 9 – Gesperrte IPs (links) und Whitelist (rechts)')
H2('Einrichtung (einmalig je Server)')
P('Für diesen Tab und für die Auto-Sperre muss auf jedem Server einmal <b>„Einrichtung (einmalig)“</b> ausgeführt werden '
  '(auch im Tab „Angriffe“ als „Einrichtung / Update“). In einem Terminal gibt man ggf. das sudo-Passwort ein. Angelegt werden:')
BUL(['die <b>permanente Sperrliste</b> (nftables-Tabelle <font name="Mono">inet serveradmin</font>, greift für SSH, Web und Mail) '
     'samt Dienst, der sie bei jedem Start lädt,',
     'die <b>Auto-Sperre</b> (Timer alle 10 Minuten, zunächst ausgeschaltet),',
     'eine <b>sudo-Regel</b>, die ServerAdmin genau die nötigen Befehle ohne Passwort erlaubt.'])
P('Die Einrichtung kann jederzeit wiederholt werden (z. B. nach einem Programm-Update) – vorhandene Sperren und Einstellungen bleiben erhalten.')
H2('Gesperrte IPs')
BUL(['Angezeigt werden Sperren von <b>fail2ban</b> (z. B. Jail sshd, mit Restzeit), von <b>Mailcow</b> (Mail-Logins, Denylist) '
     'und die <b>permanenten</b> Sperren (rot).',
     'Zeile anklicken setzt das Häkchen. Dann: <b>Markierte freigeben</b>, <b>Freigeben + whitelisten</b> oder <b>Markierte permanent sperren</b>.',
     'Unten kann man eine IP, ein Netz oder eine <b>Wildcard</b> dauerhaft sperren:'])
TAB([['Eingabe', 'wird zu', 'Adressen'], ['45.148.10.121', '45.148.10.121', '1'], ['45.148.10.*', '45.148.10.0/24', '256'],
     ['45.148.*.*', '45.148.0.0/16', '65.536'], ['45.*.*.*', '45.0.0.0/8', '16,7 Mio.']], [5, 6, 6])
H2('Whitelist')
P('Einträge auf der Whitelist werden <b>nie</b> gesperrt – weder von fail2ban, noch von Mailcow, noch von der permanenten Sperrliste '
  'oder der Auto-Sperre. <b>„Meine IP“</b> trägt die aktuelle eigene IP ein. Systemeinträge (127.0.0.0/8, ::1) sind grau und fest.')
BOX('<b>Schutz gegen Aussperren:</b> Die eigene SSH-Verbindung, die Server-IPs, interne Netze (Docker!) und alle Whitelist-Einträge '
    'lassen sich nicht sperren; Bereiche größer als /8 werden abgelehnt.<br/><b>Notfall</b> (über die Konsole des Hosters): '
    '<font name="Mono">sudo nft delete table inet serveradmin</font> hebt alle permanenten Sperren sofort auf.')

# ---------------------------------------------------------------- 11
H1('11. Tab „Angriffe“ und Auto-Sperre')
IMGS('09-angriffe.png', 'Bild 10 – Log-Analyse pro IP, unten die Sperr-Aktionen, rechts die Auto-Sperre')
H2('Analyse')
P('Oben wählt man den <b>Zeitraum</b> (1 Stunde bis 30 Tage), die <b>Quellen</b> und ab wie vielen Versuchen eine IP angezeigt wird, dann <b>Analysieren</b>.')
TAB([['Quelle', 'Was gezählt wird'],
     ['SSH', 'falsche Passwörter, unbekannte Benutzer, abgebrochene Anmeldungen'],
     ['Mail-Versand (SMTP)', 'fehlgeschlagene SMTP-Anmeldungen (SASL)'],
     ['Postfach (IMAP/POP)', 'fehlgeschlagene IMAP/POP-Anmeldungen (auch über Webmail)'],
     ['Web', 'Zugriffe auf typische Angriffsziele (wp-login.php, .env, phpmyadmin …) und abgewiesene Logins (401/403) im Nginx Proxy Manager']],
    [4.5, 12.5])
P('Die Liste zeigt pro IP: Summe, Anzahl je Quelle, erster/letzter Versuch, das /24-<b>Netz</b>, wie viele angreifende IPs und '
  'wie viele Versuche insgesamt aus diesem Netz kommen, welche Benutzer bzw. Ziele probiert wurden und den Status. '
  'Ein Klick auf einen Spaltenkopf sortiert.')
TAB([['Status', 'Bedeutung'], ['(leer)', 'normaler Angreifer'], ['gesperrt (rot)', 'steht schon auf der permanenten Sperrliste'],
     ['Whitelist (grau)', 'freigegeben, nicht sperrbar'],
     ['geschützt (grau)', 'interne Adresse (z. B. Docker), Server-IP oder die eigene Verbindung – nie sperrbar'],
     ['Login OK! (gelb)', 'von dieser IP gab es auch <b>erfolgreiche</b> Anmeldungen (z. B. ein Familienmitglied mit falsch gespeichertem Passwort) – vor dem Sperren fragt das Tool nach']],
    [4, 13])
H2('Sperren aus der Analyse')
BUL(['<b>Alle ab Mindestzahl markieren</b> – markiert alle IPs ab der eingestellten Zahl (ohne Whitelist, geschützte, gesperrte und „Login OK!“).',
     '<b>Netze markieren</b> – markiert alle IPs aus Netzen mit mindestens <i>x</i> angreifenden IPs <b>und</b> mindestens <i>y</i> Versuchen im Netz (0 = egal).',
     '<b>Markierte permanent sperren</b> bzw. <b>Markierte als Netz sperren</b> (ganzes /24-Netz).',
     'Feld <b>IP/Netz/Wildcard</b> + „Permanent sperren“ wie im Tab „Sperren &amp; Whitelist“.'])
H2('Auto-Sperre')
P('Die Auto-Sperre läuft <b>auf dem Server</b> alle 10 Minuten – auch wenn der PC ausgeschaltet ist. '
  'Jede Quelle hat eine <b>eigene Grenze</b>. Eine IP wird gesperrt, sobald <b>irgendeine</b> Quelle ihre eigene Grenze erreicht. '
  'So kann man z. B. SSH schon ab 10 Versuchen sperren, Web aber erst ab 100. Einstellungen rechts:')
BUL(['<b>Auto-Sperre aktiv</b> – ein/aus',
     '<b>Grenze je Quelle</b>: SSH, Mail-Versand (SMTP), Postfach (IMAP/POP), Web – jeweils „ab x Fehlversuchen“. '
     'Eine <b>0</b> bedeutet: diese Quelle löst nicht aus.',
     '<b>innerhalb von</b> – der Zeitraum, über den gezählt wird (1 Stunde bis 7 Tage)',
     '<b>/24-Netz sperren</b> ab <i>x</i> IPs im Netz <b>und</b> ab <i>y</i> Versuchen im Netz (beide 0 = keine Netzsperren)',
     '<b>Speichern</b>, <b>Jetzt ausführen</b> (sofortiger Durchlauf), <b>Protokoll anzeigen</b> (wer wann warum gesperrt wurde)'])
TAB([['Empfehlung für den Start', 'Grenze (innerhalb 24 Stunden)'], ['SSH', '10'], ['Mail-Versand (SMTP)', '20'],
     ['Postfach (IMAP/POP)', '20'], ['Web', '0 (aus) – oder hoch, z. B. 100; Scanner sind harmloser als Login-Angriffe'],
     ['Netzsperre', '2 IPs und 50 Versuche im Netz']], [6, 11])
BOX('Web-Treffer enthalten viele harmlose Scanner und gelegentlich Besucher mit Tippfehlern – deshalb Web gar nicht oder nur mit '
    'hoher Grenze auslösen lassen. Nie gesperrt werden Whitelist, IPs mit erfolgreichem Login, interne Netze, Cloudflare-Netze '
    '(iCloud Private Relay/WARP) und die Server-IPs.')

# ---------------------------------------------------------------- 12
H1('12. Tab „Software“')
IMGS('11-software.png', 'Bild 11 – Server-Programme per Haken installieren oder entfernen; der Status wird beim Öffnen erkannt')
P('In diesem Tab installiert und entfernt man gängige Server-Programme per Mausklick. Beim Öffnen prüft ServerAdmin für jeden '
  'Eintrag, ob er installiert und – bei Diensten – aktiv ist, und setzt die Häkchen entsprechend.')
BUL(['<b>Haken setzen</b> = installieren, <b>Haken entfernen</b> = deinstallieren.',
     '<b>Änderungen anwenden</b> – zeigt zuerst eine Zusammenfassung; nach der Bestätigung laufen die Installationen bzw. '
     'Entfernungen (<font name="Mono">apt-get</font>) in einem Terminalfenster. Danach im Tool auf <b>Aktualisieren</b> klicken.',
     '<b>Haken zurücksetzen</b> – verwirft die Auswahl und stellt den tatsächlich installierten Stand wieder her.',
     'Die Spalte <b>Status</b> zeigt „aktiv“, „installiert“, „installiert (Dienst aus)“ oder „nicht installiert“.'])
P('Enthalten sind nützliche Grundprogramme aus vier Bereichen:')
TAB([['Bereich', 'Programme'],
     ['Sicherheit', 'OpenSSH-Server, fail2ban, ufw-Firewall, nftables, Auto-Updates (unattended-upgrades)'],
     ['Infrastruktur', 'Docker, certbot'],
     ['Diagnose', 'needrestart, htop, ncdu, lsof, net-tools, dig/nslookup, mtr'],
     ['Werkzeuge', 'git, curl, wget, rsync, tmux, jq, unzip']], [3.5, 13.5])
BOX('<b>Geschützt:</b> <b>OpenSSH-Server</b> und <b>Docker</b> lassen sich hier nicht abhaken – ein Entfernen würde den '
    'Fernzugang bzw. alle Container zerstören. Sie werden grau und fest angehakt angezeigt. Der Tab arbeitet nur auf '
    'Debian/Ubuntu (apt); auf anderen Systemen ist er deaktiviert.')

# ---------------------------------------------------------------- 13
H1('13. Tab „Traffic“')
IMGS('12-traffic.png', 'Bild 12 – Traffic-Verlauf (vnstat) und die Top-Verursacher pro Container und pro Gegenstelle')
P('Dieser Tab beantwortet die Frage „wer verbraucht meinen Traffic?“ – praktisch z. B. bei einer Warnung des Rechenzentrums über zu viel '
  'übertragene Daten. Dafür baut ServerAdmin auf dem Server eine kleine Verlaufsdatenbank auf und misst alle 10 Minuten, '
  'wer wie viel sendet und empfängt. <b>„Raus“ = gesendet</b> – das ist meist der Wert, den der Hoster abrechnet.')
H2('Einrichtung (einmalig je Server)')
P('Beim ersten Mal unten auf <b>„Einrichtung / Update“</b> klicken (Terminal, ggf. sudo-Passwort). Dabei wird installiert bzw. eingeschaltet:')
BUL(['<b>vnstat</b> – zeichnet den Gesamtverlauf pro Stunde/Tag/Monat auf (wie es auch der Hoster misst),',
     '<b>conntrack</b> mit Byte-Zählung – damit lässt sich der Verkehr einzelnen Gegenstellen zuordnen,',
     'ein <b>Messdienst mit Timer</b> (alle 10 Minuten), der die Verursacher in eine Datenbank schreibt.'])
BOX('Die Aufzeichnung beginnt erst mit der Einrichtung – es gibt keine Daten aus der Vergangenheit. '
    'Erste aussagekräftige Zahlen erscheinen nach etwa 10–20 Minuten, der Tagesverlauf nach einem Tag.')
H2('Die drei Tabellen')
BUL(['<b>Gesamt pro Tag (vnstat)</b> – gesendete und empfangene Datenmenge je Tag; so sieht man sofort, an welchem Tag es viel war.',
     '<b>Top-Container im Zeitraum</b> – pro Docker-Container, wie viel er gesendet/empfangen hat (präzise aus den Zählern des Containers). '
     'Auf einem Docker-Server steckt fast der ganze Verkehr in Containern – hier sieht man den Verursacher (z. B. Nextcloud oder Mailcow).',
     '<b>Top-Gegenstellen im Zeitraum</b> – die externen IP-Adressen, mit denen am meisten Daten getauscht wurden (zeigt „wohin/woher“).'])
P('Oben wählt man den <b>Zeitraum</b> (24 Stunden, 7 Tage, 30 Tage) und klickt <b>Aktualisieren</b>. '
  '<b>Verlauf (Text)</b> zeigt die vnstat-Grafiken (pro Stunde/Tag/Monat) im Ausgabefenster. '
  '<b>Jetzt messen</b> löst sofort eine Messung aus, statt auf den 10-Minuten-Takt zu warten.')
BOX('Nur für Debian/Ubuntu (apt). Die Container-Werte enthalten auch internen Verkehr zwischen Containern; '
    'für „wie viel ging wirklich nach außen“ ist die Spalte „Raus“ bei den Gegenstellen am aussagekräftigsten.')

# ---------------------------------------------------------------- 14
H1('14. Tab „Sonstiges“')
IMGS('10-sonstiges.png', 'Bild 13 – „Erkannte Ausstattung“: was ServerAdmin auf dem Server gefunden hat', maxh=10)
BUL(['<b>Server komplett einrichten…</b> – prüft den Server, installiert in einem Rutsch fehlende Pakete '
     '(nftables, fail2ban, vnstat, conntrack) und richtet anschließend Sperrliste, Auto-Sperre und Traffic-Messung ein. '
     'Ideal für einen frisch aufgesetzten Server. Bereits Vorhandenes bleibt erhalten; Docker wird nicht automatisch installiert (dafür der Tab „Software“).',
     '<b>Server wechseln…</b> – zurück zur Server-Auswahl',
     '<b>Erkannte Ausstattung</b> – Betriebssystem, Paketmanager, Docker-Modus, Mailcow-Ordner, Proxy-Netz, laufende Dienste',
     '<b>SSH-Terminal öffnen</b>',
     '<b>NPM-Admin per Tunnel</b> – öffnet die Admin-Oberfläche des Nginx Proxy Managers über einen SSH-Tunnel (http://localhost:8181)',
     '<b>Ausgabe kopieren / speichern</b> – z. B. um sie jemandem zu zeigen'])

# ---------------------------------------------------------------- 15
H1('15. Fehlerbehebung')
TAB([['Problem', 'Lösung'],
     ['„Verbindung fehlgeschlagen“ beim Verbinden', 'Mit „Verbindung testen“ prüfen. Ist der Schlüssel auf dem Server eingetragen? '
      'In einer Eingabeaufforderung <font name="Mono">ssh &lt;alias&gt;</font> probieren.'],
     ['Button grau', 'Maus darüber halten – dort steht, was auf dem Server fehlt (z. B. Docker oder Mailcow).'],
     ['„KEIN ZUGRIFF (sudo)“ oder „nicht eingerichtet“', '„Einrichtung (einmalig)“ ausführen und danach „Aktualisieren“.'],
     ['Nach einem Programm-Update von ServerAdmin', 'Einmal „Einrichtung / Update“ je Server, damit Auto-Sperre und Auswertung auf dem Server aktualisiert werden.'],
     ['Man hat sich ausgesperrt', 'Über die Konsole des Hosters anmelden und <font name="Mono">sudo nft delete table inet serveradmin</font> ausführen, '
      'danach die eigene IP auf die Whitelist setzen.'],
     ['Ein Container läuft nach dem Update noch mit dem alten Image (Status NEU)', '„Projekt aktualisieren“ erneut ausführen – das Tool erstellt den Container dann gezielt neu.'],
     ['Fenster-Probleme nachvollziehen', '<font name="Mono">pwsh -File ServerAdmin.ps1 -Server &lt;alias&gt; -SelfTest</font> – Protokoll in %TEMP%\\serveradmin-selftest.log']],
    [5.5, 11.5])

# ---------------------------------------------------------------- 16
H1('16. Für Fortgeschrittene: Kommandozeile')
P('Jede lesende Aktion lässt sich auch ohne Fenster ausführen:')
CODE('pwsh -File ServerAdmin.ps1 -Server <alias> -Run Detect\n'
     'pwsh -File ServerAdmin.ps1 -Server <alias> -Run Health\n'
     'pwsh -File ServerAdmin.ps1 -Server <alias> -Run DnsCheck -Domain example.org\n'
     'pwsh -File ServerAdmin.ps1 -Server <alias> -SelfTest')
P('Weitere Aktionen: AppUpdates, Updates, Certs, MailQueue, MailLog, ContainerList, ContainerStats, Ports, Logins, BanList.')
H2('Was auf dem Server angelegt wird')
TAB([['Pfad', 'Zweck'],
     ['/etc/serveradmin/blocklist.txt, blocklist.nft', 'permanente Sperrliste'],
     ['serveradmin-blocklist.service', 'lädt die Sperrliste beim Start'],
     ['/usr/local/sbin/serveradmin-autoban, /usr/local/lib/serveradmin/', 'Auto-Sperre und Log-Auswertung'],
     ['serveradmin-autoban.timer, /etc/serveradmin/autoban.conf', 'Zeitplan (alle 10 Min.) und Einstellungen'],
     ['/var/log/serveradmin-autoban.log', 'Protokoll der Auto-Sperre'],
     ['/etc/fail2ban/jail.d/zz-serveradmin-whitelist.local', 'Whitelist für fail2ban'],
     ['/etc/sudoers.d/serveradmin', 'erlaubt genau die nötigen Befehle ohne Passwort'],
     ['/usr/local/lib/serveradmin/traffic.py, /var/lib/serveradmin/traffic.db', 'Traffic-Collector und seine Datenbank'],
     ['serveradmin-traffic.timer, /etc/serveradmin/traffic.conf', 'Traffic-Messung (alle 10 Min.) und Interface-Einstellung']], [8, 9])
P('<i>Alle Bildschirmfotos in dieser Anleitung zeigen Beispieldaten; Domains und IP-Adressen der Server wurden ersetzt.</i>')

doc = Doc(OUT)
doc.multiBuild(S)
print('PDF erstellt:', OUT)
