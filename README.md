# Airband (local build)

Personal fork of Airband by kaeden.codes (MIT, see LICENSE). Keeps AirPods Pro 2+ / AirPods 4
in 48 kHz High Stereo while the mic is in use. Needs macOS 26+, Apple silicon, Xcode 26 or newer.

## What changed from the original
- Sparkle auto updater removed (package, code, menu items, Info.plist keys, build steps).
  The app makes zero network connections. Nobody can push new code to it.
- Bundle ID changed to com.nicolasaustin.airband-local so it never matches the original app.
- Release, DMG, CI and mirror scripts removed. Always ad hoc signed on your own Mac.
- Optional App Sandbox build with no network entitlement, so macOS enforces "no network."

## Code improvements in this fork
- Idle detection counts every kind of input (drags, middle clicks, gestures), not a short list.
- After an idle pause, High Stereo comes back within about 3 seconds of you returning (was up to 20).
- Idle timer gets a tolerance so macOS batches its wakeups and saves battery.
- Removed dead code: an unused log mirror that copied the whole log on every entry, and an unused preview initializer.
- Internal queue and test names no longer use the original author's identifier.

## Build
Works with the Xcode Command Line Tools alone. `swift test` needs the full Xcode app
(it provides XCTest), so skip it if you only have the Command Line Tools.

    swift test                            # full Xcode only
    ./scripts/build-app.sh                # normal build
    SANDBOX=1 ./scripts/build-app.sh      # sandboxed, network blocked by macOS
    open dist/Airband.app

If the sandboxed build fails to switch modes, use the normal build. It still has no network code.
Quit and delete the original Airband first so the two don't fight over your AirPods.

## Verify it yourself
    grep -rn "URLSession\|http" Sources      # should return nothing
    codesign -d --entitlements - dist/Airband.app
