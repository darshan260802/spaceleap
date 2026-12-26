#!/bin/sh
# Builds the app into dist. Its name comes from Resources/Info.plist.
# A stable signature lets macOS keep the app's permissions between builds. The script uses the certificate named in
# SIGN_ID, or a local "Spaceleap" one if present, and otherwise signs without a certificate.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product Assistant
BIN="$(swift build -c release --show-bin-path)/Assistant"
NAME="$(plutil -extract CFBundleName raw Resources/Info.plist)"
APP="dist/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
cp -R Resources/Voice "$APP/Contents/Resources/Voice"
SIGN="${SIGN_ID:-}"
if [ -z "$SIGN" ]; then
    SIGN="-"
    if security find-identity -p codesigning | grep -q '"Spaceleap"'; then SIGN="Spaceleap"; fi
fi
codesign --force --sign "$SIGN" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
