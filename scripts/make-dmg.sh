#!/bin/sh
# Builds the app and packs it into dist/<name>-<version>.dmg.
set -eu
cd "$(dirname "$0")/.."
./scripts/build-app.sh
NAME="$(plutil -extract CFBundleName raw Resources/Info.plist)"
VERSION="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
APP="dist/$NAME.app"
DMG="dist/$NAME-$VERSION.dmg"
# With a new signature every time, users would have to allow every permission again after each update.
if codesign -dv "$APP" 2>&1 | grep -q '^Signature=adhoc'; then
    echo "Sign releases with a certificate: set SIGN_ID" >&2
    exit 1
fi
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp -R "$APP" "$WORK/$NAME.app"
ln -s /Applications "$WORK/Applications"
cp scripts/how-to-open.txt "$WORK/How to open $NAME.txt"
rm -f "$DMG"
hdiutil create -quiet -volname "$NAME" -srcfolder "$WORK" -fs HFS+ -format ULFO "$DMG"
# Uploaded under this name, so one address always gives the newest version.
cp "$DMG" "dist/$NAME.dmg"
echo "Built $DMG and dist/$NAME.dmg"
shasum -a 256 "$DMG"
