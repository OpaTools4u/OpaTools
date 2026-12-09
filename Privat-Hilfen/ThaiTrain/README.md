# ThaiTrain

Thai-Sprechtrainer für umgangssprachliche Alltagsphrasen mit Fokus auf Aussprache. Die Oberfläche ist auf Deutsch.

## Start

### Windows
**`ThaiTrain-starten.bat`** doppelklicken. Das Skript startet einen kleinen lokalen Server (PowerShell, `ThaiTrain-server.ps1`, Port 8765, **kein Python nötig**) und öffnet `http://localhost:8765/Thai-Sprechtrainer.html`. Beim ersten Nachsprechen einmal **„Beim Besuch der Website erlauben“** wählen, danach fragt der Browser nicht mehr. Das minimierte Server-Fenster offen lassen, solange du übst. Details stehen in `Anleitung-Thai-Stimme-Windows11.html`.

### Kubuntu / Linux
`./start.sh` ausführen, das Terminal offen lassen und mit Strg+C beenden. Nachsprechen geht nur in Google Chrome. Details stehen in `Anleitung-Kubuntu.html`.

Ein Doppelklick auf `Thai-Sprechtrainer.html` funktioniert auch. Bei `file://` fragt der Browser aber bei jedem Nachsprechen neu nach dem Mikrofon.

## Pakete

- `ThaiTrain-Windows.zip`: Trainer, Audiodateien, `ThaiTrain-starten.bat` + `ThaiTrain-server.ps1`, `make_audio.bat`/`.py` und die Windows-Anleitung
- `ThaiTrain-Kubuntu.zip`: Trainer, Audiodateien, `start.sh`, `make_audio.sh`/`.py` und die Kubuntu-Anleitung

## Inhalt

- Rund 70 Phrasen in 6 Themen: Begrüßen, Nachfragen, Essen, Einkaufen, Unterwegs, Smalltalk
- Thai-Schrift, Umschrift mit Tonzeichen, deutsche Bedeutung und Aussprachetipps
- Silben nach Ton eingefärbt: mittel, tief, fallend, hoch, steigend
- Hören in normalem und langsamem Tempo
- Nachsprechen mit Spracherkennung (th-TH) und Prozentwert
- Karteikarten mit 5 Fächern in zwei Modi: Deutsch → Thai sprechen, Hören → verstehen
- Umschalter Mann/Frau für ครับ oder ค่ะ/คะ und ผม oder ฉัน

## Stimmen

| Stimme | Quelle | Offline |
|---|---|---|
| Premwadee / Niwat (Natural) | Edge, online | nein |
| Pattara | Windows-Sprachausgabe Thai | ja |

Pattara installieren: Einstellungen → Zeit und Sprache → Sprache und Region → Sprache hinzufügen → Thai → nur „Text-zu-Sprache“ anhaken.

Für das Nachsprechen braucht die Spracherkennung von Edge Internet.

### Audiodateien für andere Browser (Firefox, Chrome, Handy)

Die Audiodateien sind in den ZIP-Paketen schon enthalten. Neu erzeugen: unter Windows `make_audio.bat` einmal doppelklicken, unter Linux `./make_audio.sh` ausführen. Dafür muss Python installiert sein (`winget install Python.Python.3.12` oder python.org mit „Add to PATH“). Das Skript installiert `edge-tts` und erzeugt im Ordner `audio/` MP3s mit der Stimme Niwat, je Phrase normal und langsam. Das braucht einmal Internet und dauert ein paar Minuten.

Danach den Ordner **ThaiTrain** komplett weitergeben. Der Trainer erkennt die Dateien selbst und zeigt unter Stimme „Niwat · Audiodateien (offline)“. Die Dateien heißen nach einem Hash des Thai-Texts. Wer Phrasen ergänzt, startet das Skript nach dem Eintragen der Texte in `make_audio.py` neu, schon vorhandene Dateien werden übersprungen.

Die Edge-Stimmen sind nur für den privaten Gebrauch gedacht, die MP3s also nicht öffentlich verbreiten.

## Online-Version

https://claude.ai/artifact/Mi7ZPLHDxUCPsfaw64uKvn (Claude-Artifact)

## Daten

Der Lernfortschritt wird im `localStorage` des Browsers gespeichert. Phrasen ergänzt man im Array `PH` im `<script>`-Block. Dabei gilt:

- `{P}` steht für die Höflichkeitspartikel.
- `{I}` steht für „ich“.
- `q:1` markiert eine Frage.
- Die Tonzeichen in `ro` bestimmen die Farbe der Silbe.
