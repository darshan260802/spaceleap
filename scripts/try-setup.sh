#!/bin/sh
# Opens the setup in "Spaceleap Setup Test", a copy with settings, data and permissions of its own. The real app is never changed.
#   fresh    as on a Mac that never had Spaceleap
#   update   as after updating from 1.10.0, starting from a copy of the real app's settings
#   open     as it was left, to see that the setup doesn't come back
set -eu
cd "$(dirname "$0")/.."
VARIANT="Setup Test"
ID="app.spaceleap.SetupTest"
REAL="app.spaceleap.Spaceleap"
APP="dist/Spaceleap $VARIANT.app"
MODE="${1:-}"
case "$MODE" in fresh|update|open) ;; *) echo "Usage: sh scripts/try-setup.sh fresh|update|open" >&2; exit 1 ;; esac

pkill -f "Spaceleap $VARIANT.app/Contents/MacOS" || true
if [ ! -d "$APP" ]; then VARIANT="$VARIANT" sh scripts/build-app.sh; fi
if [ "$MODE" != open ]; then
    # Let the old copy finish saving first.
    sleep 1
    defaults delete "$ID" >/dev/null 2>&1 || true
    rm -rf "$HOME/Library/Application Support/$ID"
    tccutil reset All "$ID" >/dev/null 2>&1 || true
fi
if [ "$MODE" = update ]; then
    WORK="$(mktemp -d)"
    trap 'rm -rf "$WORK"' EXIT
    # Only the settings. Keys, sign-in, memory and the learned voice stay with the real app.
    JSON="$(defaults export "$REAL" - | plutil -extract settings raw -o - - | base64 -d)"
    printf %s "$JSON" > "$WORK/settings.json"
    # Versions up to 1.10.0 never saved this.
    plutil -remove setup "$WORK/settings.json" >/dev/null 2>&1 || true
    defaults write "$ID" settings -data "$(xxd -p "$WORK/settings.json" | tr -d '\n')"
fi
open "$APP"
echo "Opened $APP ($MODE)"
