#!/usr/bin/env bash
# Packages dist/Airband.app into dist/Airband.dmg with an Applications shortcut.
set -euo pipefail

cd "$(dirname "$0")/.."

APP="dist/Airband.app"
DMG="dist/Airband.dmg"

if [[ ! -d "$APP" ]]; then
    echo "error: ${APP} not found; run scripts/build-app.sh first" >&2
    exit 1
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "${STAGE}/Airband.app"
ln -s /Applications "${STAGE}/Applications"

rm -f "$DMG"
hdiutil create -volname "Airband" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
echo "==> Built ${DMG}"
