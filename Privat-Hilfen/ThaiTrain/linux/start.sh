#!/usr/bin/env bash
# Startet den Thai Sprechtrainer ueber http://localhost, damit der Browser
# die Mikrofonfreigabe dauerhaft speichert.
cd "$(dirname "$(readlink -f "$0")")" || exit 1
PORT=8765
URL="http://localhost:$PORT/Thai-Sprechtrainer.html"
if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 fehlt. Installieren mit:  sudo apt install python3"; read -r; exit 1
fi
if (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then
  xdg-open "$URL" >/dev/null 2>&1 &
  exit 0
fi
python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1 &
SRV=$!
trap 'kill $SRV 2>/dev/null' EXIT INT TERM
sleep 1
xdg-open "$URL" >/dev/null 2>&1 &
echo "Thai Sprechtrainer laeuft auf $URL"
echo "Dieses Fenster offen lassen. Beenden mit Strg+C."
wait $SRV
