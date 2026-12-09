@echo off
REM LanAnalyser unter Windows starten. Doppelklick genuegt.
setlocal
cd /d "%~dp0"

set "PY="
where py >nul 2>nul && set "PY=py -3"
if not defined PY where python >nul 2>nul && set "PY=python"
if not defined PY goto :nopython

if exist ".venv\Scripts\python.exe" goto :install
echo Richte LanAnalyser einmalig ein ...
%PY% -m venv .venv
if errorlevel 1 goto :fail

:install
".venv\Scripts\python.exe" -m pip install --disable-pip-version-check -q -r requirements.txt
if errorlevel 1 goto :fail

".venv\Scripts\python.exe" -m lananalyser %*
goto :eof

:nopython
echo.
echo Python wurde nicht gefunden.
echo Bitte Python 3.11 oder neuer installieren, z. B. in einer Eingabeaufforderung mit:
echo     winget install Python.Python.3.12
echo oder von https://www.python.org/downloads/ (Haken bei "Add python.exe to PATH" setzen).
echo Danach start.bat erneut doppelklicken.
echo.
pause
exit /b 1

:fail
echo.
echo Einrichtung fehlgeschlagen. Bitte die Meldungen oben pruefen.
pause
exit /b 1
