@echo off
rem Baut LanAnalyser-Weitergabe.zip im Hauptordner neu (leere Version zur Weitergabe an Dritte).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Weitergabe-ZIP-erstellen.ps1"
pause
