#!/usr/bin/env bash
# Signs the app with the release certificate, in a temporary keychain that is
# deleted on exit:
#   .github/release/sign.sh <app>
# P12_BASE64 and P12_PASSWORD are the release-signing environment's secrets.
# The certificate must be the one pinned in apps/macos/signing/release-cert.sha256.
# Runs only our own scripts and Apple's tools: never code from the app.
set -euo pipefail

APP="$1"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WANT="$(tr -d '[:space:]' < "$ROOT/apps/macos/signing/release-cert.sha256" | tr 'a-f' 'A-F')"
WORK="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/signing.XXXXXX")"
KC="$WORK/release.keychain-db"
SEARCH=()
while IFS= read -r k; do SEARCH+=("$(sed -e 's/^ *"//' -e 's/"$//' <<<"$k")"); done < <(security list-keychains -d user)
cleanup() {
    security list-keychains -d user -s "${SEARCH[@]}" 2>/dev/null || true
    security delete-keychain "$KC" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

[ -n "${P12_BASE64:-}" ] && [ -n "${P12_PASSWORD:-}" ] || { echo "sign: no signing key" >&2; exit 1; }

KCPASS="$(openssl rand -hex 24)"
security create-keychain -p "$KCPASS" "$KC"
security set-keychain-settings -lut 3600 "$KC"
security unlock-keychain -p "$KCPASS" "$KC"
printf '%s' "$P12_BASE64" | base64 -D > "$WORK/signing.p12"
security import "$WORK/signing.p12" -k "$KC" -f pkcs12 -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null
rm -f "$WORK/signing.p12"
# Lets codesign use the key without a dialog.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KCPASS" "$KC" >/dev/null

# codesign finds the private key through the search list, even with --keychain; restored on exit.
security list-keychains -d user -s "$KC" "${SEARCH[@]}"

# The identity whose certificate is the pinned one, by its SHA-1.
SHA1="$(security find-certificate -a -Z "$KC" | awk -v want="$WANT" '
    /^SHA-256 hash:/ { sha256 = $3 }
    /^SHA-1 hash:/ { if (sha256 == want) { print $3; exit } }')"
[ -n "$SHA1" ] || { echo "sign: the key's certificate is not the pinned one ($WANT)" >&2; exit 1; }

# One small signature first, so a keychain problem fails here with codesign's own reason.
cp /usr/bin/true "$WORK/probe"
if ! out="$(codesign --force --keychain "$KC" --sign "$SHA1" "$WORK/probe" 2>&1)"; then
    echo "sign: codesign can't use the key: $out" >&2
    security find-identity -p codesigning "$KC" >&2 || true
    exit 1
fi

OPENVOICE_SIGN_KEYCHAIN="$KC" "$ROOT/apps/macos/scripts/sign-app.sh" "$APP" "$SHA1"
