#!/bin/sh
# Builds the app into dist. Its name comes from Resources/Info.plist.
# A stable signature lets macOS keep the app's permissions between builds. The script uses the certificate named in
# SIGN_ID, or a local "Spaceleap" one if present, and otherwise signs without a certificate.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product Assistant
PRODUCTS="$(swift build -c release --show-bin-path)"
BIN="$PRODUCTS/Assistant"
NAME="$(plutil -extract CFBundleName raw Resources/Info.plist)"
APP="dist/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Claude Code is for local builds until Anthropic has said that a published app may use it.
if [ "${CLAUDE_CODE:-}" = 1 ]; then plutil -insert OffersClaudeCode -bool true "$APP/Contents/Info.plist"; fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
cp -R Resources/Voice "$APP/Contents/Resources/Voice"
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
echo "Built $APP"
