#!/bin/bash
# Doppelklick im Finder: holt die neueste Version von GitHub, baut sie,
# installiert sie nach /Applications und startet die App.
#
# Optional: FORCE=1 erzwingt einen Neubau, auch wenn schon aktuell.

REPO="freeDxvid/PDFConverter"
BRANCH="${BRANCH:-main}"
TARGET="${TARGET:-/Applications/DropConvert.app}"
HERE="$(cd "$(dirname "$0")" && pwd)"

echo "=== DropConvert Update ==="
echo

# Immer das neueste update.sh von GitHub nehmen, sonst das lokale
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
if curl -fsSL "https://raw.githubusercontent.com/$REPO/$BRANCH/update.sh" -o "$TMP/update.sh"; then
  SCRIPT="$TMP/update.sh"
elif [ -f "$HERE/update.sh" ]; then
  SCRIPT="$HERE/update.sh"
else
  echo "Fehler: GitHub nicht erreichbar und kein lokales update.sh gefunden."
  read -n 1 -s -r -p "Taste drücken zum Schließen …"
  exit 1
fi

# Laufende App beenden, damit sie sauber ersetzt wird
osascript -e 'tell application "DropConvert" to quit' >/dev/null 2>&1 || true

if BRANCH="$BRANCH" bash "$SCRIPT" "$TARGET"; then
  echo
  echo "Starte DropConvert …"
  open "$TARGET"
  echo "Fertig. Dieses Fenster kann geschlossen werden."
  sleep 2
else
  echo
  echo "Update fehlgeschlagen. Details: ~/Library/Logs/DropConvert-update.log"
  read -n 1 -s -r -p "Taste drücken zum Schließen …"
  exit 1
fi
