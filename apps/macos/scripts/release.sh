#!/usr/bin/env bash
# Builds a release of OpenVoice as a disk image, then checks it:
#   ./scripts/release.sh
# The version is 0.1.N, N the number of commits up to HEAD: every commit on
# main is a release (AGENTS.md). Output: .build/OpenVoice-0.1.N-arm64.dmg.
#
# OPENVOICE_SIGN_IDENTITY: the certificate to sign with (its name or SHA-1);
# ad hoc otherwise. A fixed one keeps permission grants across updates.
# OPENVOICE_NOTARY_PROFILE: a notarytool keychain profile. With it (and a
# Developer ID identity) the app gets the hardened runtime and a secure
# timestamp, and the disk image is notarized and stapled.
set -euo pipefail

cd "$(dirname "$0")/.."

if [ "$(uname -m)" != arm64 ]; then
    echo "error: OpenVoice releases are built on Apple silicon." >&2
    exit 1
fi

BUILD="$(git rev-list --count HEAD)"
VERSION="0.1.$BUILD"
IDENTITY="${OPENVOICE_SIGN_IDENTITY:--}"
NOTARY="${OPENVOICE_NOTARY_PROFILE:-}"
APP=".build/OpenVoice.app"
DMG=".build/OpenVoice-$VERSION-arm64.dmg"

if [ -n "$NOTARY" ] && [ "$IDENTITY" = - ]; then
    echo "error: notarizing needs a Developer ID (OPENVOICE_SIGN_IDENTITY)." >&2
    exit 1
fi

echo "==> OpenVoice $VERSION"
OPENVOICE_VERSION="$VERSION" OPENVOICE_BUILD="$BUILD" ./scripts/build-app.sh release

if [ -n "$NOTARY" ]; then
    # Notarization requires the hardened runtime and a secure timestamp.
    echo "==> codesign with the hardened runtime"
    codesign --force --options runtime --timestamp --entitlements scripts/OpenVoice.entitlements \
        --identifier dev.openvoice.app --sign "$IDENTITY" "$APP"
fi

echo "==> $DMG"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "OpenVoice $VERSION" -srcfolder "$STAGE" -fs HFS+ -format ULMO "$DMG"

if [ -n "$NOTARY" ]; then
    # Only a notarized build signs its disk image: Gatekeeper refuses to open
    # a downloaded one signed by any other certificate, but opens an unsigned
    # one and checks the app inside.
    codesign --force --sign "$IDENTITY" --timestamp "$DMG"
    echo "==> notarytool submit (this takes a few minutes)"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY" --wait
    xcrun stapler staple "$DMG"
fi

./scripts/release-verify.sh "$DMG" "$VERSION"
shasum -a 256 "$DMG"
