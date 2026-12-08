#!/usr/bin/env bash
# Builds Airband from this folder and installs it to /Applications.
# Usage: ./scripts/install.sh
set -euo pipefail

cd "$(dirname "$0")/.."

say() { printf '\n==> %s\n' "$1"; }
fail() { printf '\nerror: %s\n' "$1" >&2; exit 1; }

say "Checking your Mac"
[[ "$(uname -m)" == "arm64" ]] || fail "Airband needs an Apple silicon Mac (M1 or newer)."
major="$(sw_vers -productVersion | cut -d. -f1)"
(( major >= 15 )) || fail "Airband needs macOS 15 Sequoia or newer. You have $(sw_vers -productVersion)."

if ! xcode-select -p >/dev/null 2>&1; then
    xcode-select --install || true
    fail "Apple's Command Line Tools are installing now. When the installer finishes, run ./scripts/install.sh again."
fi

sdk="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo 0)"
if (( ${sdk%%.*} < 26 )); then
    fail "Your Command Line Tools are too old (macOS SDK ${sdk}). Open System Settings > General > Software Update and install the latest Command Line Tools, then run ./scripts/install.sh again."
fi

if pgrep -x Airband >/dev/null 2>&1; then
    say "Quitting the running copy of Airband"
    osascript -e 'tell application id "com.nicolasaustin.airband-local" to quit' >/dev/null 2>&1 || pkill -x Airband || true
    sleep 2
fi

say "Building (this takes about 30 seconds)"
./scripts/build-app.sh

say "Installing to /Applications"
rm -rf /Applications/Airband.app
ditto dist/Airband.app /Applications/Airband.app

say "Opening Airband"
open /Applications/Airband.app

cat <<'EOF'

Done. Look for the waveform icon in your menu bar, near the clock.
Click it, connect your AirPods, and flip the switch on.
EOF
