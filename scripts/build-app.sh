#!/bin/sh
# Builds dist/MacBot.app.
# A stable signature lets macOS keep MacBot's permissions between builds. The script uses the certificate named in
# MACBOT_SIGN_ID, or a local "MacBot Development" one if present, and otherwise signs without a certificate.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product MacBot
BIN="$(swift build -c release --show-bin-path)/MacBot"
APP=dist/MacBot.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacBot"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
SIGN="${MACBOT_SIGN_ID:-}"
if [ -z "$SIGN" ]; then
    SIGN="-"
    if security find-identity -p codesigning | grep -q '"MacBot Development"'; then SIGN="MacBot Development"; fi
fi
codesign --force --sign "$SIGN" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
