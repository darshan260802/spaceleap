#!/bin/sh
# Builds the app into dist. Its name comes from Resources/Info.plist.
# A stable signature lets macOS keep the app's permissions between builds. The script uses the certificate named in
# SIGN_ID, or a local "Spaceleap" one if present, and otherwise signs without a certificate.
# With VARIANT="Voice Test" it builds "Spaceleap Voice Test" instead: an app with an identity, settings and permissions of its own,
# which can run next to the real one, never updates itself and is never signed with the release certificate.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product Assistant
PRODUCTS="$(swift build -c release --show-bin-path)"
BIN="$PRODUCTS/Assistant"
NAME="$(plutil -extract CFBundleName raw Resources/Info.plist)"
VARIANT="${VARIANT:-}"
if [ -n "$VARIANT" ]; then NAME="$NAME $VARIANT"; fi
APP="dist/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -n "$VARIANT" ]; then
    PLIST="$APP/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string "app.spaceleap.$(echo "$VARIANT" | tr -d ' ')" "$PLIST"
    for KEY in CFBundleName CFBundleDisplayName CFBundleExecutable; do plutil -replace "$KEY" -string "$NAME" "$PLIST"; done
    plutil -remove UpdateFeed "$PLIST"
    plutil -insert OpensSettingsPage -string "Voice" "$PLIST"
    SIGN_ID="-"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
cp -R Resources/Voice "$APP/Contents/Resources/Voice"
cp -R Resources/Memory "$APP/Contents/Resources/Memory"
cp -R Resources/Speech "$APP/Contents/Resources/Speech"
# The speech engine. Only the part for this kind of Mac, and without its headers.
ENGINE="$APP/Contents/Frameworks/CTranscribe.framework"
mkdir -p "$APP/Contents/Frameworks"
cp -R "$PRODUCTS/CTranscribe.framework" "$ENGINE"
rm -rf "$ENGINE/Headers" "$ENGINE/Modules" "$ENGINE/Versions/A/Headers" "$ENGINE/Versions/A/Modules"
if lipo -archs "$ENGINE/Versions/A/CTranscribe" | grep -q ' '; then
    lipo "$ENGINE/Versions/A/CTranscribe" -thin "$(uname -m)" -output "$ENGINE/Versions/A/CTranscribe"
fi
SIGN="${SIGN_ID:-}"
if [ -z "$SIGN" ]; then
    SIGN="-"
    if security find-identity -p codesigning | grep -q '"Spaceleap"'; then SIGN="Spaceleap"; fi
fi
codesign --force --sign "$SIGN" "$ENGINE"
codesign --force --sign "$SIGN" "$APP"
codesign --verify --strict "$APP"
if [ -n "$VARIANT" ]; then
    # Both apps may run at once, so the test one takes neither the shortcut nor the talk key. Only written the first time.
    ID="$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")"
    if ! defaults read "$ID" settings >/dev/null 2>&1; then
        JSON='{"hasFinishedWelcome":true,"setup":{"isOver":true},"shortcut":"controlOptionSpace","voice":{"startsListening":false,"talkKey":"off","switchesByKey":false,"wakes":false,"speaksReplies":true}}'
        defaults write "$ID" settings -data "$(printf %s "$JSON" | xxd -p | tr -d '\n')"
    fi
fi
echo "Built $APP"
