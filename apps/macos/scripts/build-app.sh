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

# Copy SwiftPM's resource bundle's *contents* into Contents/Resources
# (standard location — this is exactly where Xcode-built apps put their
# resources too), rather than the whole generated .bundle wrapper folder
# sitting loose at the .app's top level. That used to be necessary because
# the generated Bundle.module accessor's primary lookup checks
# Bundle.main.bundleURL.appendingPathComponent("..._...bundle") — i.e. the
# .app's own root — but a loose non-standard folder there made codesign
# stop recognizing this as a proper app bundle at all: `codesign -dv`
# reported a content-hash identifier instead of respecting --identifier
# below, and since that hash changes on every rebuild, TCC treated every
# rebuild as a brand-new app no matter how stable the signing identity
# was. BrandIcon.swift checks Contents/Resources directly first now, with
# Bundle.module as a fallback for plain `swift build`/`swift run` (where
# there's no Contents/Resources at all, just the generated bundle).
RESOURCE_BUNDLE="$(dirname "$BIN_PATH")/${APP_NAME}_${APP_NAME}.bundle"
if [ -d "$RESOURCE_BUNDLE" ]; then
    cp -R "$RESOURCE_BUNDLE"/* "$APP_BUNDLE/Contents/Resources/"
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
#
# --identifier is explicit and not left to codesign's own default on
# purpose: without it, codesign sometimes falls back to a hash derived
# from the binary's own content (seen in practice as "OpenVoice-<40 hex
# chars>" via `codesign -dv`) instead of reading CFBundleIdentifier from
# Info.plist — and since that hash changes on every rebuild, TCC treats
# each rebuild as a brand-new, never-approved app no matter how stable
# the signing identity itself is. Pinning it to the bundle ID is what
# actually keeps Accessibility/Input Monitoring grants across rebuilds.
IDENTITY="${OPENVOICE_SIGN_IDENTITY:--}"
echo "==> codesign --sign \"$IDENTITY\" --identifier dev.openvoice.app"
codesign --force --deep --identifier dev.openvoice.app --sign "$IDENTITY" "$APP_BUNDLE"

echo
echo "Built $APP_BUNDLE"
echo "Run it with: open \"$APP_BUNDLE\""
