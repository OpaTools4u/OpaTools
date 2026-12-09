@echo off
where pwsh >nul 2>nul
if errorlevel 1 (
  echo ServerAdmin braucht PowerShell 7.
  echo Installation:  winget install Microsoft.PowerShell
  echo oder https://aka.ms/powershell
  pause
  exit /b 1
)
start "" pwsh -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0ServerAdmin.ps1"
