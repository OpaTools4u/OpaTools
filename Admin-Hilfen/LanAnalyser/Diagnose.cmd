@echo off
REM Diagnose: fuehrt den Starter mit sichtbarer Ausgabe aus, falls LanAnalyser.vbs nicht startet.
chcp 65001 >nul
cd /d "%~dp0"
echo ==== LanAnalyser Diagnose ====
echo.
echo [Windows Script Host / .vbs]
assoc .vbs
reg query "HKLM\Software\Microsoft\Windows Script Host\Settings" /v Enabled 2>nul
reg query "HKCU\Software\Microsoft\Windows Script Host\Settings" /v Enabled 2>nul
echo.
echo [PowerShell]
powershell -NoProfile -Command "Write-Host 'Version:' $PSVersionTable.PSVersion; Write-Host 'Sprachmodus:' $ExecutionContext.SessionState.LanguageMode; Get-ExecutionPolicy -List | Format-Table -AutoSize | Out-String | Write-Host"
echo.
echo ==== Starter mit sichtbarer Ausgabe ====
powershell -NoProfile -ExecutionPolicy Bypass -Command "$LA_APP='%~dp0app'; $LA_DEBUG=1; & ([scriptblock]::Create([IO.File]::ReadAllText($LA_APP + '\launcher.ps1')))"
echo.
echo Fertig. Falls LanAnalyser nicht laeuft: bitte einen Screenshot dieses Fensters an Claude schicken.
pause
