#!/usr/bin/env bash
# LanAnalyser unter Linux/macOS ohne Docker starten
set -e
cd "$(dirname "$0")"
[ -x .venv/bin/python ] || python3 -m venv .venv
.venv/bin/python -m pip install --disable-pip-version-check -q -r requirements.txt
exec .venv/bin/python -m lananalyser "$@"
