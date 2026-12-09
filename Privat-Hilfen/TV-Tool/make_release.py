"""Erzeugt das Weitergabe-Paket TV-Tool_v<Version>.zip im Programmordner.

Es kommen nur die Programmdateien hinein (feste Liste), keine eigenen Daten wie Geraeteliste,
Nextcloud-Zugaenge, Scans, Sicherungen, Protokolle oder heruntergeladene Hilfsprogramme.
Aufruf: python make_release.py
"""
import re
import sys
import zipfile
from pathlib import Path

BASE = Path(__file__).resolve().parent
FILES = [
    "TV-Tool starten.cmd", "TV-Tool.pyw", "app.py", "tvtool.py", "fdroid.py", "nextcloud.py",
    "setup_tools.py", "ui.html", "knowledge.json", "README.md", "LIZENZ.txt", "TV-Tool Anleitung.pdf",
]
# Private Angaben, die nie im Paket landen duerfen (eigene Server, Konten, Netz).
FORBIDDEN = [r"yournumber\.one", r"fernseher:", r"ferrokarr:", r"192\.168\.178\.(25|29|35)\b"]


def main() -> int:
    version = re.search(r'VERSION = "([^"]+)"', (BASE / "app.py").read_text(encoding="utf-8")).group(1)
    out = BASE / f"TV-Tool_v{version}.zip"
    missing = [f for f in FILES if not (BASE / f).exists()]
    if missing:
        print("Fehlende Dateien:", ", ".join(missing))
        return 1
    for f in FILES:
        if f.endswith(".pdf"):
            continue
        text = (BASE / f).read_text(encoding="utf-8", errors="replace")
        for pat in FORBIDDEN:
            if re.search(pat, text):
                print(f"Abbruch: private Angabe ({pat}) in {f}")
                return 1
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for f in FILES:
            z.write(BASE / f, f"TV-Tool/{f}")
    print(f"{out.name} erstellt ({out.stat().st_size / 1024:.0f} KB, {len(FILES)} Dateien)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
