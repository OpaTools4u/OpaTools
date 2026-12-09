@echo off
rem TV-Tool starten - prueft Python, bietet beim ersten Start eine Desktop-Verknuepfung an.
setlocal
cd /d "%~dp0"

set "PYW="
for %%P in (pyw.exe pythonw.exe) do if not defined PYW for /f "delims=" %%F in ('where %%P 2^>nul') do if not defined PYW set "PYW=%%F"

if not defined PYW (
  echo.
  echo  Das TV-Tool braucht Python 3.10 oder neuer. Python wurde nicht gefunden.
  echo.
  echo  Variante 1: Jetzt automatisch ueber winget installieren.
  echo  Variante 2: Selbst von https://www.python.org/downloads/ installieren
  echo              ^(beim Setup "Add python.exe to PATH" anhaken^).
  echo.
  choice /c JN /m "Python jetzt mit winget installieren"
  if errorlevel 2 (
    start "" "https://www.python.org/downloads/"
    exit /b 1
  )
  winget install --id Python.Python.3.13 -e --accept-package-agreements --accept-source-agreements
  echo.
  echo  Fertig. Bitte diese Datei jetzt noch einmal starten.
  pause
  exit /b 0
)

if not exist "%~dp0.verknuepfung-gefragt" (
  echo. > "%~dp0.verknuepfung-gefragt"
  choice /c JN /m "Desktop-Verknuepfung fuer das TV-Tool anlegen"
  if not errorlevel 2 (
    powershell -NoProfile -Command "$d=[Environment]::GetFolderPath('Desktop'); $s=(New-Object -ComObject WScript.Shell).CreateShortcut(\"$d\TV-Tool.lnk\"); $s.TargetPath='%PYW%'; $s.Arguments='\"%~dp0TV-Tool.pyw\"'; $s.WorkingDirectory='%~dp0'; $s.IconLocation='C:\Windows\System32\imageres.dll,186'; $s.Description='Android-TVs verwalten'; $s.Save()"
  )
)

start "" "%PYW%" "%~dp0TV-Tool.pyw"
endlocal
