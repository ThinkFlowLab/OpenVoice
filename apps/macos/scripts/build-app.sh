#!/usr/bin/env bash
# Builds the SPM executable and wraps it in a minimal .app bundle, since
# `swift build` alone produces a bare executable — macOS won't show
# permission prompts (Microphone / Input Monitoring / Accessibility)
# correctly, or respect LSUIElement, for anything that isn't a proper
# bundle with an Info.plist.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="OpenVoice"
CONFIG="${1:-debug}"

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"

BIN_PATH=".build/$CONFIG/$APP_NAME"
APP_BUNDLE=".build/$APP_NAME.app"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# SwiftPM's generated Bundle.module accessor looks for this bundle directly
# under Bundle.main.bundleURL (the .app's own root, not Contents/Resources) —
# see resource_bundle_accessor.swift under .build/. Without this, any
# Bundle.module.path(forResource:...) lookup (e.g. the brand icon SVG) would
# fatalError the first time this .app is actually launched via `open`.
RESOURCE_BUNDLE="$(dirname "$BIN_PATH")/${APP_NAME}_${APP_NAME}.bundle"
if [ -d "$RESOURCE_BUNDLE" ]; then
    cp -R "$RESOURCE_BUNDLE" "$APP_BUNDLE/${APP_NAME}_${APP_NAME}.bundle"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>dev.openvoice.app</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>OpenVoice needs the microphone to transcribe what you say.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

# Ad-hoc signing ("-") by default so this works with zero setup. If TCC
# permissions (Accessibility / Input Monitoring) seem to reset every time
# you rebuild, that's the known ad-hoc-signing-identity-instability issue —
# create a local "Code Signing" certificate in Keychain Access and re-run
# with: OPENVOICE_SIGN_IDENTITY="Your Cert Name" ./scripts/build-app.sh
IDENTITY="${OPENVOICE_SIGN_IDENTITY:--}"
echo "==> codesign --sign \"$IDENTITY\""
codesign --force --deep --sign "$IDENTITY" "$APP_BUNDLE"

echo
echo "Built $APP_BUNDLE"
echo "Run it with: open \"$APP_BUNDLE\""
