#!/bin/bash
# Holt die neueste Version von DropConvert von GitHub, baut sie und installiert sie.
#
#   ./update.sh                      -> installiert/aktualisiert /Applications/DropConvert.app
#   ./update.sh /Pfad/DropConvert.app -> aktualisiert die App an diesem Ort
#   FORCE=1 ./update.sh              -> auch neu bauen, wenn schon aktuell
#
# Wird auch vom "UPDATE"-Knopf in der App aufgerufen.
set -euo pipefail

REPO="freeDxvid/PDFConverter"
BRANCH="${BRANCH:-main}"
TARGET="${1:-/Applications/DropConvert.app}"
LOG="$HOME/Library/Logs/DropConvert-update.log"

mkdir -p "$(dirname "$LOG")"
: > "$LOG"
log() { echo "$*" | tee -a "$LOG"; }
fail() { log "ERROR: $*"; exit 1; }

command -v git >/dev/null 2>&1 && xcrun --find swiftc >/dev/null 2>&1 \
  || fail "Xcode Command Line Tools fehlen. Im Terminal ausführen: xcode-select --install"

log "Suche nach Updates ($REPO, $BRANCH) …"
LATEST=$(git ls-remote "https://github.com/$REPO.git" "refs/heads/$BRANCH" 2>>"$LOG" | cut -f1)
[ -n "$LATEST" ] || fail "GitHub nicht erreichbar. Internetverbindung prüfen."

CURRENT=""
if [ -f "$TARGET/Contents/Info.plist" ]; then
  CURRENT=$(/usr/libexec/PlistBuddy -c "Print :DCCommit" "$TARGET/Contents/Info.plist" 2>/dev/null || true)
fi
if [ "$LATEST" = "$CURRENT" ] && [ "${FORCE:-0}" != "1" ]; then
  log "Bereits aktuell (${LATEST:0:7})."
  echo "RESULT: UP_TO_DATE"
  exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

log "Lade Version ${LATEST:0:7} …"
curl -fsSL "https://codeload.github.com/$REPO/tar.gz/$LATEST" -o "$TMP/src.tar.gz" 2>>"$LOG" \
  || fail "Download fehlgeschlagen."
mkdir "$TMP/src"
tar -xzf "$TMP/src.tar.gz" -C "$TMP/src" --strip-components 1 || fail "Archiv defekt."

log "Baue …"
DC_COMMIT="$LATEST" NO_DMG=1 bash "$TMP/src/build.sh" >>"$LOG" 2>&1 \
  || fail "Build fehlgeschlagen."
[ -d "$TMP/src/DropConvert.app" ] || fail "Build hat keine App erzeugt."

log "Installiere nach $TARGET …"
mkdir -p "$(dirname "$TARGET")" 2>/dev/null || true
[ -w "$(dirname "$TARGET")" ] || fail "Keine Schreibrechte für $(dirname "$TARGET")."
rm -rf "$TARGET.old"
[ -e "$TARGET" ] && mv "$TARGET" "$TARGET.old"
if ditto "$TMP/src/DropConvert.app" "$TARGET"; then
  rm -rf "$TARGET.old"
else
  rm -rf "$TARGET"
  [ -e "$TARGET.old" ] && mv "$TARGET.old" "$TARGET"
  fail "Kopieren fehlgeschlagen, alte Version wiederhergestellt."
fi

log "Fertig: ${LATEST:0:7} installiert."
echo "RESULT: UPDATED $LATEST"
