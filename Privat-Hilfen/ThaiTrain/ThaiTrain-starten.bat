@echo off
rem Startet den Thai Sprechtrainer ueber http://localhost:8765 (ohne Python, nutzt PowerShell von Windows).
cd /d "%~dp0"
start "ThaiTrain Server - offen lassen" /min powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ThaiTrain-server.ps1"
