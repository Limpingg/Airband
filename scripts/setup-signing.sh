#!/usr/bin/env bash
# Creates a signing certificate that stays on this Mac, so every Airband build carries the
# same signature. Without it each build is signed "ad hoc", macOS sees every update as a
# different app, and it asks for microphone access again after each one.
#
# What it makes, once:
#   ~/Library/Keychains/airband-signing.keychain-db   a separate keychain holding one self-signed
#                                                     certificate named "Airband Local Signing"
# Nothing is sent anywhere, and your login keychain's contents aren't touched. The keychain
# password below is not a secret: the certificate is trusted by nobody and only gives Airband
# builds on this Mac a stable identity.
#
# Undo: security delete-keychain ~/Library/Keychains/airband-signing.keychain-db
#
# Usage: ./scripts/setup-signing.sh     (install.sh runs it for you)
set -euo pipefail

IDENTITY="Airband Local Signing"
KEYCHAIN="${HOME}/Library/Keychains/airband-signing.keychain-db"
KEYCHAIN_PASS="airband-local"

if [[ -f "$KEYCHAIN" ]] \
    && security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN" 2>/dev/null \
    && security find-certificate -c "$IDENTITY" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "Signing certificate already set up."
    exit 0
fi

echo "Creating a local signing certificate (one time)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "${TMP}/cert.cfg" <<CFG
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = ${IDENTITY}
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CFG

# /usr/bin/openssl is the LibreSSL that ships with macOS. Its .p12 files import cleanly;
# Homebrew's OpenSSL 3 writes a format the security tool rejects.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -config "${TMP}/cert.cfg" -keyout "${TMP}/key.pem" -out "${TMP}/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -name "$IDENTITY" \
    -inkey "${TMP}/key.pem" -in "${TMP}/cert.pem" -out "${TMP}/identity.p12" -passout pass:airband

# A half-made keychain from an earlier failed run would block create-keychain.
[[ -f "$KEYCHAIN" ]] && security delete-keychain "$KEYCHAIN" 2>/dev/null || true
security create-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"                      # no auto-lock timer
security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
security import "${TMP}/identity.p12" -k "$KEYCHAIN" -P airband -T /usr/bin/codesign >/dev/null
# Lets codesign use the key without a password dialog.
security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASS" "$KEYCHAIN" >/dev/null

# codesign finds identities through the keychain search list, so add this one to it.
existing=()
while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"; line="${line%\"}"; line="${line#\"}"
    [[ -n "$line" && "$line" != "$KEYCHAIN" ]] && existing+=("$line")
done < <(security list-keychains -d user)
# The ${x[@]+...} form keeps macOS's old bash 3.2 from failing on an empty list.
security list-keychains -d user -s ${existing[@]+"${existing[@]}"} "$KEYCHAIN"

echo "Done: \"${IDENTITY}\" in ${KEYCHAIN}"
