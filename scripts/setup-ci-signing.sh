#!/usr/bin/env bash
# One-time: gives GitHub a copy of your Airband signing certificate, so GitHub can build and
# publish releases for you. After this you never need Terminal to release.
#
# It exports the certificate from ~/Library/Keychains/airband-signing.keychain-db, locks the
# copy with a random password, and stores both as encrypted secrets on your GitHub repo
# (SIGNING_P12_BASE64 and SIGNING_P12_PASSWORD). Secrets can't be read back by anyone,
# including you. Only this repo's release workflow uses them.
#
# Undo: delete the two secrets under the repo's Settings > Secrets and variables > Actions.
set -euo pipefail

cd "$(dirname "$0")/.."

fail() { printf '\nerror: %s\n' "$1" >&2; exit 1; }

KEYCHAIN="${HOME}/Library/Keychains/airband-signing.keychain-db"
KEYCHAIN_PASS="airband-local"

command -v gh >/dev/null || fail "install GitHub's tool first: brew install gh && gh auth login"
gh auth status >/dev/null 2>&1 || fail "sign in first: gh auth login"
[[ -f "$KEYCHAIN" ]] || fail "no signing certificate yet. Run ./scripts/install.sh first."

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
EXPORT_PASS="$(/usr/bin/openssl rand -hex 24)"

security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
security export -k "$KEYCHAIN" -t identities -f pkcs12 -P "$EXPORT_PASS" -o "${TMP}/identity.p12" \
    || fail "couldn't export the certificate. If macOS showed a prompt, click Allow and run this again."
[[ -s "${TMP}/identity.p12" ]] || fail "the export came out empty."

base64 -i "${TMP}/identity.p12" | gh secret set SIGNING_P12_BASE64
printf '%s' "$EXPORT_PASS" | gh secret set SIGNING_P12_PASSWORD

echo
echo "Done. GitHub now builds and publishes a release whenever a version tag is pushed."
