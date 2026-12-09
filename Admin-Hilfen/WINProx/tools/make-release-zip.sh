#!/usr/bin/env bash
# Erzeugt WinProx-<Version>.zip mit der EXE und einer Kurzbeschreibung der Funktionen.
# Aufruf: tools/make-release-zip.sh <exe-datei> <zielordner>   (im Projektordner ausführen)
set -euo pipefail
EXE=${1:?EXE-Datei angeben}
OUT=${2:-.}
VER=$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' src/WinProx.App/WinProx.App.csproj | head -1)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cp "$EXE" "$TMP/WinProx-$VER.exe"
{
  printf 'WinProx %s – Proxmox VE unter Windows verwalten\r\n' "$VER"
  printf '(c) R.Hecker, Freeware. Stand: %s\r\n\r\n' "$(date +%Y-%m-%d)"
  printf 'Start: WinProx-%s.exe doppelklicken (Windows 10/11 x64, kein .NET nötig).\r\n' "$VER"
  printf 'Alle Aktionen laufen auf dem Proxmox-Server (API/SSH), nicht auf dem Windows-PC.\r\n\r\n'
  printf 'FUNKTIONEN\r\n==========\r\n'
  # Tabelle "Bereich | Was geht" aus der README in Klartext umwandeln
  awk -F'|' '/^## Funktionen/{f=1;next} f&&/^## /{exit} f&&/^\| /&&$2!~/Bereich/&&$2!~/---/{
      b=$2; w=$3; gsub(/^ +| +$/,"",b); gsub(/^ +| +$/,"",w); gsub(/\*\*|`/,"",w)
      printf "\n%s\r\n  %s\r\n", b, w }' README.md
  printf '\r\nAusführliche, bebilderte Hilfe: im Programm über den Button "Hilfe".\r\n'
} > "$TMP/FUNKTIONEN.txt"
rm -f "$OUT/WinProx-$VER.zip"
(cd "$TMP" && zip -q -9 "WinProx-$VER.zip" "WinProx-$VER.exe" FUNKTIONEN.txt)
mv "$TMP/WinProx-$VER.zip" "$OUT/"
echo "$OUT/WinProx-$VER.zip"
