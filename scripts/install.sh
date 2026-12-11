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

sdk="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
sdk="${sdk:-0}"
if (( ${sdk%%.*} < 26 )); then
    fail "Your Command Line Tools are too old (macOS SDK ${sdk}). Open System Settings > General > Software Update and install the latest Command Line Tools, then run ./scripts/install.sh again."
fi

# A fixed local signature keeps macOS from asking for the microphone again after every update.
say "Checking the signing certificate"
./scripts/setup-signing.sh || echo "note: couldn't set up the signing certificate. Airband still works, but macOS will ask for microphone access after each update."

# Build first. If it fails, the copy you're running stays up and untouched.
say "Building (this takes about a minute)"
./scripts/build-app.sh

if pgrep -x Airband >/dev/null 2>&1; then
    say "Quitting the running copy of Airband"
    osascript -e 'tell application id "com.nicolasaustin.airband-local" to quit' >/dev/null 2>&1 || pkill -x Airband || true
    for _ in $(seq 1 50); do pgrep -x Airband >/dev/null 2>&1 || break; sleep 0.2; done
fi

say "Installing to /Applications"
rm -rf /Applications/Airband.app
ditto dist/Airband.app /Applications/Airband.app

say "Opening Airband"
# Right after a quit, macOS sometimes refuses the launch (error -600). Retry for a few seconds.
opened=0
for _ in 1 2 3 4 5 6; do
    if open /Applications/Airband.app 2>/dev/null; then opened=1; break; fi
    sleep 1
done
[[ "$opened" == "1" ]] || fail "Airband is installed, but macOS wouldn't open it yet. Open it from your Applications folder."

cat <<'EOF'

Done. Look for the waveform icon in your menu bar, near the clock.
Click it, connect your AirPods, and flip the switch on.
EOF
