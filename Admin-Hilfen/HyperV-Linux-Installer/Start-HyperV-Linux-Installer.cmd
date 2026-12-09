@echo off
rem Startet den Hyper-V Linux-Installer (fordert Administratorrechte an)
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0HyperV-Linux-Installer.ps1"
