#!/usr/bin/env bash
# Checks a release disk image from release.sh:
#   ./scripts/release-verify.sh <dmg> [version]
# The app and an Applications link are on it; the app is OpenVoice for
# Apple silicon, a menu bar app that asks for the microphone, at the version
# given; its signature is valid; a Developer ID build has the hardened
# runtime, and its disk image is notarized.
set -euo pipefail

DMG="$1"
WANT="${2:-}"
fail() { echo "release-verify: $*" >&2; exit 1; }

MOUNT="$(mktemp -d)"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MOUNT" "$DMG"
trap 'hdiutil detach -quiet "$MOUNT"; rmdir "$MOUNT"' EXIT

APP="$MOUNT/OpenVoice.app"
[ -d "$APP" ] || fail "no OpenVoice.app on the disk image"
[ "$(readlink "$MOUNT/Applications")" = /Applications ] || fail "no Applications link"

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist" 2>/dev/null; }
[ "$(plist CFBundleIdentifier)" = dev.openvoice.app ] || fail "bundle ID is not dev.openvoice.app"
VERSION="$(plist CFBundleShortVersionString)"
[ -z "$WANT" ] || [ "$VERSION" = "$WANT" ] || fail "version $VERSION, expected $WANT"
[ "$(plist LSUIElement)" = true ] || fail "not a menu bar app (LSUIElement)"
[ -n "$(plist NSMicrophoneUsageDescription)" ] || fail "no NSMicrophoneUsageDescription"
lipo -archs "$APP/Contents/MacOS/OpenVoice" | grep -qw arm64 || fail "not built for arm64"

HOST="$APP/Contents/Resources/host"
PYTHONPATH="$HOST/site-packages:$HOST/src" "$HOST/python/bin/python3" -s -c "import host.sessions.app" 2>/dev/null \
    || fail "the bundled host doesn't start"
PYTHONPATH="$APP/Contents/Resources/runtime/site-packages" "$HOST/python/bin/python3" -s -c \
    "from vllm.platforms import current_platform as p; assert 'metal' in type(p).__name__.lower()" 2>/dev/null \
    || fail "the bundled vllm-metal doesn't load"
PYTHONPATH="$APP/Contents/Resources/runtime/site-packages" "$HOST/python/bin/python3" -s -c \
    "from mlx_audio.stt.utils import load_model
from transformers.models import auto, qwen2, qwen3, qwen3_asr, whisper; import mlx_vlm, mlx_lm.models.qwen3" 2>/dev/null \
    || fail "the bundled runtime is missing a model's code"

codesign --verify --deep --strict "$APP" || fail "the signature is not valid"
INFO="$(codesign -dvv "$APP" 2>&1)"
grep -q "^Identifier=dev.openvoice.app$" <<<"$INFO" || fail "the signature's identifier is not dev.openvoice.app"
if grep -q "^Authority=Developer ID Application" <<<"$INFO"; then
    grep -q "flags=.*runtime" <<<"$INFO" || fail "a Developer ID build without the hardened runtime"
    xcrun stapler validate -q "$DMG" || fail "the disk image is not notarized"
fi

echo "release-verify: OpenVoice $VERSION OK ($(grep '^Authority=' <<<"$INFO" | head -1 || echo ad hoc))"
