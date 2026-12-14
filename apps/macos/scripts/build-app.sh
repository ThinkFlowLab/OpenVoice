#!/usr/bin/env bash
# Builds the SwiftPM executable and wraps it in an .app bundle. A bare
# executable gets a Dock icon (no LSUIElement) and the wrong permission
# prompts: macOS attributes them to the terminal that launched it.
#   ./scripts/build-app.sh [debug|release]
# OPENVOICE_SIGN_IDENTITY names a code-signing certificate; ad-hoc otherwise.
# OPENVOICE_VERSION and OPENVOICE_BUILD set the bundle's version (release.sh
# passes 0.1.N and N, N the commit count); a plain dev build computes the
# same from git, so About (issue #218) shows a real version instead of a
# placeholder. OPENVOICE_WITH_HOST=1 puts the host inside
# (scripts/bundle-host.sh), OPENVOICE_WITH_RUNTIME=1 also the model runtime
# (scripts/bundle-runtime.sh), OPENVOICE_HARDENED=1 signs with the hardened
# runtime and a timestamp, as notarization needs; release.sh sets both as
# needed.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="OpenVoice"
BUNDLE_ID="dev.openvoice.app"
CONFIG="${1:-debug}"
BUILD="${OPENVOICE_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
VERSION="${OPENVOICE_VERSION:-0.1.$BUILD}"

# From the macOS 27 SDK on, SwiftUI's @State is a macro whose compiler plugin
# ships with Xcode, not with the Command Line Tools; a Tools-only build fails
# on every @State. Stop early with the fix instead.
DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
SDK_MAJOR="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null | cut -d. -f1)"
if [[ "$DEV_DIR" == *CommandLineTools* ]] && [ "${SDK_MAJOR:-0}" -ge 27 ] \
    && ! ls "$DEV_DIR"/usr/lib/swift/host/plugins/*SwiftUIMacros* >/dev/null 2>&1; then
    echo "error: building OpenVoice needs Xcode; only the Command Line Tools are selected ($DEV_DIR)." >&2
    if [ -d /Applications/Xcode.app ]; then
        echo "Xcode is installed. Select it, then run this script again:" >&2
    else
        echo "Install Xcode from the App Store, open it once, then run:" >&2
    fi
    echo "  sudo xcode-select -s /Applications/Xcode.app" >&2
    exit 1
fi

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP_BUNDLE=".build/$APP_NAME.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# SwiftPM resources go in Contents/Resources, as in any app. Copy the files,
# not the generated bundle: the native build system puts them at the bundle's
# top level, the default swiftbuild one (Swift 6.4+) in its Contents/Resources.
RESOURCE_BUNDLE="$BIN_DIR/${APP_NAME}_${APP_NAME}.bundle"
if [ -d "$RESOURCE_BUNDLE/Contents/Resources" ]; then
    cp -R "$RESOURCE_BUNDLE/Contents/Resources"/. "$APP_BUNDLE/Contents/Resources/"
elif [ -d "$RESOURCE_BUNDLE" ]; then
    cp -R "$RESOURCE_BUNDLE"/. "$APP_BUNDLE/Contents/Resources/"
fi

# The product mark, shared with the docs rather than copied into the sources.
cp ../../docs/assets/openvoice-mark.svg "$APP_BUNDLE/Contents/Resources/"

# The app icon, drawn from the same mark.
ICONSET="$(swift build -c "$CONFIG" --show-bin-path)/AppIcon.iconset"
rm -rf "$ICONSET"
swift scripts/make-icon.swift ../../docs/assets/openvoice-mark.svg "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>OpenVoice listens to the microphone to transcribe what you say, on this Mac.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>With Mac actions on, Agent adds reminders in Reminders when you ask, after you confirm each one.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

if [ "${OPENVOICE_WITH_HOST:-0}" = 1 ] || [ "${OPENVOICE_WITH_RUNTIME:-0}" = 1 ]; then
    ./scripts/bundle-host.sh "$APP_BUNDLE"
fi
if [ "${OPENVOICE_WITH_RUNTIME:-0}" = 1 ]; then
    ./scripts/bundle-runtime.sh "$APP_BUNDLE"
fi

# macOS keeps permission grants per signature. --identifier pins the
# signature's identifier to the bundle ID; without it codesign can fall back
# to a hash of the binary, and every rebuild then looks like a new app. With
# ad-hoc signing ("-") grants still reset on each rebuild; a code-signing
# certificate (OPENVOICE_SIGN_IDENTITY) keeps them.
IDENTITY="${OPENVOICE_SIGN_IDENTITY:--}"
SIGN=(--force --sign "$IDENTITY")
if [ "${OPENVOICE_HARDENED:-0}" = 1 ]; then
    SIGN+=(--options runtime --timestamp)
fi
echo "==> codesign --sign \"$IDENTITY\" --identifier $BUNDLE_ID"
# Code in Resources (the host's Python and its libraries) first: a signature
# covers the files inside it, and codesign --deep doesn't reach Resources.
find "$APP_BUNDLE/Contents/Resources" -type f \( -perm -u+x -o -name '*.so' -o -name '*.dylib' \) -print0 |
    while IFS= read -r -d '' f; do
        if file -b "$f" | grep -q Mach-O; then codesign "${SIGN[@]}" "$f" 2>/dev/null; fi
    done
if [ "${OPENVOICE_HARDENED:-0}" = 1 ]; then
    SIGN+=(--entitlements scripts/OpenVoice.entitlements)
fi
codesign "${SIGN[@]}" --identifier "$BUNDLE_ID" "$APP_BUNDLE"

echo
echo "Built $APP_BUNDLE"
echo "Run it with: open \"$APP_BUNDLE\""
