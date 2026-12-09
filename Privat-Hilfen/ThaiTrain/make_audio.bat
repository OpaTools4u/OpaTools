@echo off
chcp 65001 >nul
cd /d "%~dp0"
where python >nul 2>nul || (echo Python ist nicht installiert. Im Terminal ausfuehren: winget install Python.Python.3.12  - danach dieses Fenster neu starten. & pause & exit /b)
python -m pip install --quiet --upgrade edge-tts
python make_audio.py
pause
