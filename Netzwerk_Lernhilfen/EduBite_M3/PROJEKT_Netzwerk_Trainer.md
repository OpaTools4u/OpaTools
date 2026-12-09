# PROJEKT: Netzwerk_Trainer.html (Wochenscripte W01 bis W04)

Stand: 2026-10-30. Offline-Prüfungstrainer in einer einzigen HTML-Datei, auf Deutsch. Jede Woche wird als Datenblock ergänzt.

## Stand

- W01: 265 Fragen, 75 Referenzpunkte (Netzwerkgrundlagen mit Vertiefung zur Netzwerk-Zertifizierung)
- W02: 328 Fragen, 67 Referenzpunkte (Übertragungsmedien, Verkabelung, Ethernet)
- W03: 255 Fragen, 71 Referenzpunkte (IP-Adressierung, IPv6, Routing, Ports, NAT)
- W04: 289 Fragen, 72 Referenzpunkte (Switching, VLANs, Trunking, Enterprise-WLAN, WLAN-Sicherheit)
- Gesamt: 1137 Fragen
- W04 nach Typ: 210 MC, 46 DnD (davon 9 Glossar), 10 order, 9 fill, 6 zones, 4 hot, 4 config
- Ausgabedatei: `Netzwerk_Trainer.html` (ca. 974 KB). Nicht verwechseln mit dem separaten Prüfungssimulator (eigenes Produkt).

## Aufbau der HTML

- Jede Woche ist ein eigener Block `registerWeek({id,short,title,reference:[...],questions:[...]})` in einem `<script>`.
- Jeder Block steht zwischen `<!-- ===== WOCHE Wxx : START ===== -->` und `... ENDE ===== -->`.
- Neue Wochen kommen direkt vor die Marke `<!-- >>> NEUE WOCHE HIER EINFÜGEN <<< -->`.
- Die App sortiert die Wochen nach id. Wochen sind einzeln oder kombiniert wählbar.
- Fortschritt liegt im localStorage unter `netz_trainer_v1_*`. Diese Schlüssel nie ändern, sonst gehen Fehler-, Bekannt- und Archiv-Datenbank verloren.
- Bestehen ab 72 %. Voreinstellungen für die Fragenzahl: 5, 10, 20, 30, 40, 60, 82 oder frei wählbar.

## Referenzpunkte

Format: `{id,title,num,level,group,html}`.

- Level 2 ist ein Kapitel oder eine Gruppe, Level 3 ein Punkt. Jede Frage verweist über `ref` (Liste von ids) auf Punkte.
- Quellen-Punkte nutzen `<ul class="src">`, Fußnoten `<sup class="fn">[n]</sup>`.
- Bei Level-2-Titeln die Nummer aus dem Titel entfernen, sonst steht sie doppelt in der Anzeige (Fehler aus W02/W04).
- Unnummerierte Überschriften brauchen eigene Slug-ids (W04: `1-schutz`, `7-osi`, `7-vlan`, `7-wlan`, `7-sec`, `7-fallen`, `8-vor`, `8-bei`, `8-ab`, `3.8-rotas`, `3.8-svi`, `zus`).
- Alle ids müssen eindeutig sein.

## Fragetypen

Jede Frage hat `n`, `ref`, `q`, `e` (Erklärung), optional `code` und `ctx`. IDs lauten `W0X-NNN`.

- `mc`: `o` ist ein Dict Buchstabe -> Text, `a` ist "B" oder "B,D,E"
- `dnd`: `pairs` [[links,rechts]], optional `extra` (Distraktoren), `lh`/`rh` (Kopfzeilen). 3 bis 10 Paare, rechte Seiten eindeutig.
- `order`: `items` in richtiger Reihenfolge
- `zones`: `zones` (Liste) und `items` [[Text,Zonenindex]]
- `config`: `fields` [{k,o,a}]
- `fill`: `fields` [{k,a:[akzeptierte Antworten]}]. `normFill` macht klein, entfernt Leerzeichen und ersetzt Komma durch Punkt. Keine Tausenderpunkte in Antworten.
- `hot`: `nodes`, `a` (Indexliste), optional `multi` und `ctx`

## Werkzeuge (in /home/claude/w4/src, bei neuer Session neu aufbauen)

- `qlib.py` mit Hilfsfunktionen `mc, mm, dnd, order, zones, config, fill, hot`.
  - `mc` braucht genau 3 falsche Optionen, `mm` 2 bis 4 richtige und 2 bis 3 falsche.
  - Das Mischen ist deterministisch (Seed 7000+n).
- `parse_ref.py`: Word -> Text (extract-text) -> `ref4.json`.
  - Der Text-Export liefert `#` für Kapitel und `##`/`###` für Punkte.
  - Aufzählungen im Skript sind Absätze mit Semikolons. Der Parser macht daraus Listen (Heuristik).
- `q_1.py` bis `q_5.py`: Fragen, nach Kapiteln sortiert.
- `build.py`: führt alle `q_*.py` aus, prüft Referenzen, MC-Antworten, DnD-Eindeutigkeit und Hot-Indizes und gibt Anzahl, unabgedeckte Punkte und Punkte mit nur einer Frage aus. Anschließend fügt es den Block vor der Marke in die Basisdatei ein.
- `t.py`: Playwright-Test (richtige Antworten einspeisen, `submitExam()`, erwartet 100 %).
- `t2.py`: Test des Referenz-Buttons in einer frischen Seite.

## Ablauf für eine neue Woche (W05)

1. Basis kopieren: `cp /mnt/user-data/outputs/Netzwerk_Trainer.html base_w01-w04.html`.
2. Docx -> Text, vollständig lesen.
3. `parse_ref.py` anpassen -> `ref5.json`. Struktur, ids und Titel prüfen.
4. `q_*.py` schreiben. Jeder Level-3-Punkt braucht mindestens eine Frage, Ziel ca. 250 bis 330 Fragen. Mischung: viele MC (einzeln und Mehrfach), DnD für Tabellen und Glossar, PBQs (order, zones, config, fill, hot). Erklärungen auf Deutsch. Berechnete Antworten (Subnetze und Ähnliches) mit `ipaddress` nachrechnen.
5. In `build.py` anpassen: Basispfad, `W05`, 'Woche 5', Titel, `ref5.json` und die Prüfung `'WOCHE W05' not in s`.
6. Bauen, dann `t.py` (100 %) und `t2.py` (Referenz-Button) laufen lassen. Dabei dürfen keine `pageerror` auftreten.
7. Nach `/mnt/user-data/outputs/Netzwerk_Trainer.html` kopieren und senden.

## Fallstricke

- Nach einem 100-%-Lauf im selben Browserkontext sind alle Fragen "bekannt" und der Pool ist leer. Der Referenz-Button-Test braucht deshalb eine frische Seite.
- DnD mit gleichen rechten Werten schlägt die Eindeutigkeitsprüfung fehl. Formulierungen unterscheiden oder Paare umbauen.
- DnD mit weniger als 3 Paaren schlägt die Prüfung fehl. Ein drittes Paar ergänzen.
- `json.dumps` immer mit `ensure_ascii=False` und `</` -> `<\/` ersetzen.
- Bei jedem Parser-Umbau am Ende das `emit()` nicht vergessen (sonst fehlt das letzte Kapitel).
- Dateien aus Uploads zuerst kopieren und nie im Original ändern.

## Inhaltliche Kernpunkte W04 (Prüfungsfallen aus dem Skript)

- Ein VLAN ist keine Verschlüsselung und keine Firewall. Inter-VLAN-Verkehr braucht Layer-3-Routing (Router-on-a-Stick oder SVI).
- Der Trunk verbindet VLANs nicht, er transportiert sie getrennt (802.1Q-Tag, 4 Byte, VID 12 Bit).
- Native VLAN = ungetaggt, weder Default- noch Parking-VLAN.
- SSID ist der Name, BSSID die konkrete Funkzelle, ESS der Verbund. RSSI ist nicht SNR. Abdeckung ist nicht Kapazität. Roaming ist nicht WDS. Control Plane ist nicht Data Plane.
- WEP: RC4 mit 24-Bit-IV. TKIP ist nur eine Übergangslösung. WPA2 nutzt AES-CCMP. WPA3-Personal nutzt SAE, der Vier-Wege-Handshake bleibt. OWE verschlüsselt ohne Identitätsprüfung.
- 802.1X: Supplicant, Authenticator, Authentication Server. RADIUS nutzt UDP 1812/1813 (alt 1645/1646). EAPOL hat keinen Port. EAP-TLS braucht PKI.
- PMF (802.11w) schützt ausgewählte Management-Frames, aber nicht vor Jamming. WIDS erkennt, WIPS kann zusätzlich reagieren. Ein unbekannter AP ist erst ein Befund, kein Beweis.
- Ein Neustart ist keine Diagnose. Diagnose von unten nach oben: Strom/PoE -> Kabel -> Port -> VLAN/Trunk -> IP/DHCP -> Routing/ACL.
