#!/usr/bin/env bash
# Puts OpenVoice.app and an Applications link on a disk image:
#   ./scripts/make-dmg.sh <app> <dmg> <version>
set -euo pipefail

APP="$1"
DMG="$2"
VERSION="$3"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/OpenVoice.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
# hdiutil now and then fails on a busy machine (GitHub's runners: "Resource busy"); try again.
for attempt in 1 2 3; do
    hdiutil create -quiet -volname "OpenVoice $VERSION" -srcfolder "$STAGE" -fs HFS+ -format ULMO "$DMG" && break
    if [ "$attempt" = 3 ]; then df -h "$(dirname "$DMG")" "$STAGE" >&2; exit 1; fi
    echo "hdiutil create failed, attempt $attempt of 3; trying again" >&2
    rm -f "$DMG"
    sleep 15
done
