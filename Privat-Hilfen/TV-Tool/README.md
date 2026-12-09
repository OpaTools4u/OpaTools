# TV-Tool

Android-TVs im Heimnetz vom PC aus analysieren, aufräumen, aktualisieren und mit Nextcloud (über Kodi) verbinden.

## Start
1. ZIP in einen eigenen Ordner entpacken.
2. Doppelklick auf **„TV-Tool starten.cmd“** (prüft Python, legt auf Wunsch eine Desktop-Verknüpfung an).
3. Beim ersten Start „Platform-Tools jetzt laden“ klicken.

Ausführliche Hilfe: **TV-Tool Anleitung.pdf** (auch im Tool über „📖 Anleitung“).
Nutzungsbedingungen: **LIZENZ.txt**.

## Voraussetzungen
Windows 10/11, Python 3.10+, Microsoft Edge, Android-TV mit eingeschaltetem (Netzwerk-)Debugging.

## Dateien
- `TV-Tool starten.cmd`, `TV-Tool.pyw` – Start
- `app.py`, `ui.html` – Programmfenster, `tvtool.py` – Einlesen/Auswertung (auch Kommandozeile)
- `fdroid.py` – F-Droid-Suche, `nextcloud.py` – Nextcloud/Kodi, `setup_tools.py` – Einrichtung von adb/scrcpy
- `knowledge.json` – Einstufung der Apps (frei erweiterbar)

Eigene Daten (Geräteliste, Nextcloud-Zugänge, Scans, Sicherungen, Protokoll) entstehen erst bei der Nutzung
im Programmordner. Zur Weitergabe immer das originale ZIP verwenden, nicht den eigenen Programmordner.

© 2026 Robert Hecker
