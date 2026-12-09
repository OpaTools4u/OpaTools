#!/usr/bin/env bash
# Erzeugt fehlende MP3-Dateien (Stimme Niwat) im Ordner audio/. Braucht Internet.
cd "$(dirname "$(readlink -f "$0")")" || exit 1
if [ ! -x .venv/bin/python ]; then
  python3 -m venv .venv || { echo "Bitte installieren:  sudo apt install python3-venv"; exit 1; }
fi
.venv/bin/pip install --quiet --upgrade edge-tts && .venv/bin/python make_audio.py
