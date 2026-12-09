# Startet LanAnalyser ohne Konsolenfenster (wird von launcher.ps1 mit pythonw.exe aufgerufen).
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
os.chdir(HERE)

from lananalyser.__main__ import main  # noqa: E402

main()
