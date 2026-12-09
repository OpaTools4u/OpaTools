@echo off
setlocal
cd /d "%~dp0"
title SmartCheck

rem ---- Python suchen ----
set "PY="
where pyw >nul 2>nul && set "PY=pyw"
if not defined PY where pythonw >nul 2>nul && set "PY=pythonw"
if not defined PY (
  echo Python wurde nicht gefunden.
  echo Ich installiere Python 3.12 ueber winget ...
  winget install -e --id Python.Python.3.12 --accept-package-agreements --accept-source-agreements
  echo.
  echo Bitte dieses Fenster schliessen und start.bat noch einmal starten.
  pause
  exit /b 1
)

rem ---- ADB (platform-tools) holen, falls nicht vorhanden ----
if not exist "platform-tools\adb.exe" if not exist "..\platform-tools\adb.exe" (
  where adb >nul 2>nul
  if errorlevel 1 (
    echo ADB wird heruntergeladen ^(Android platform-tools von Google^) ...
    powershell -NoProfile -ExecutionPolicy Bypass -Command ^
      "$ProgressPreference='SilentlyContinue';" ^
      "Invoke-WebRequest 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip' -OutFile 'platform-tools.zip';" ^
      "Expand-Archive -Force 'platform-tools.zip' '.';" ^
      "Remove-Item 'platform-tools.zip'"
    if not exist "platform-tools\adb.exe" (
      echo Download fehlgeschlagen. Bitte Internetverbindung pruefen.
      pause
      exit /b 1
    )
  )
)

start "" %PY% smartcheck.py
