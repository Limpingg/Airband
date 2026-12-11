#!/usr/bin/env bash
# Builds dist/Airband.app: release binary, language resources, the app icon,
# and an ad hoc code signature. No third party frameworks.
#
# Works with full Xcode or the Command Line Tools alone. Without Xcode's actool,
# the icon is a plain AppIcon.icns made with sips and iconutil.
#
# Environment:
#   DEVELOPER_DIR   Xcode to build with (default: Xcode if installed, else the Command Line Tools)
#   VERSION         CFBundleShortVersionString (default: derived from git tags/HEAD)
#   BUILD_NUMBER    CFBundleVersion (default: git rev-list --count HEAD)
#   SIGN_IDENTITY   codesign identity; "-" for ad hoc. Default: the local certificate from
#                   scripts/setup-signing.sh when it exists (keeps macOS permissions across
#                   updates), otherwise ad hoc.
#   RELEASE_BUILD=1 build for a downloadable release: no source folder recorded. The app
#                   updates itself from RELEASE_REPO's GitHub Releases instead.
#   RELEASE_REPO    owner/repo for those releases (default: Limpingg/Airband).
#   SANDBOX=1       sign with App Sandbox, so macOS blocks every network connection.
#                   The in-app updater can't run git in the sandbox, so updates stop working.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="Airband"
DIST="dist"
APP="${DIST}/${APP_NAME}.app"
ENTITLEMENTS="Resources/Airband.entitlements"
[[ "${SANDBOX:-0}" == "1" ]] && ENTITLEMENTS="Resources/Airband.sandboxed.entitlements"

# Use full Xcode when installed, otherwise fall back to the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
    if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
        DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    else
        DEVELOPER_DIR="$(xcode-select -p)"
    fi
fi
export DEVELOPER_DIR
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export SDKROOT
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" Resources/Info.plist)"
SWIFT="$(xcrun --find swift)"
# SwiftPM's link step stamps an older SDK version into LC_BUILD_VERSION than the
# SDK it compiled against; AppKit keys Liquid Glass behavior off that stamp.
SWIFT_BUILD=("$SWIFT" build -c release --arch arm64
    -Xswiftc -sdk -Xswiftc "$SDKROOT"
    -Xlinker -platform_version -Xlinker macos -Xlinker "$MIN_MACOS" -Xlinker "$SDK_VERSION")

# Prefer the certificate from scripts/setup-signing.sh. A stable signature means macOS keeps
# the microphone permission across rebuilds instead of asking again after every update.
LOCAL_IDENTITY="Airband Local Signing"
LOCAL_KEYCHAIN="${HOME}/Library/Keychains/airband-signing.keychain-db"
LOCAL_KEYCHAIN_PASS="airband-local"
USE_LOCAL_IDENTITY=0
if [[ -z "${SIGN_IDENTITY:-}" && -f "$LOCAL_KEYCHAIN" ]] \
    && security unlock-keychain -p "$LOCAL_KEYCHAIN_PASS" "$LOCAL_KEYCHAIN" 2>/dev/null \
    && security find-certificate -c "$LOCAL_IDENTITY" "$LOCAL_KEYCHAIN" >/dev/null 2>&1; then
    SIGN_IDENTITY="$LOCAL_IDENTITY"
    USE_LOCAL_IDENTITY=1
fi
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

echo "==> Building ${APP_NAME} (SDK ${SDK_VERSION}: ${SDKROOT})"
"${SWIFT_BUILD[@]}"
BIN_DIR="$("${SWIFT_BUILD[@]}" --show-bin-path)"

echo "==> Checking LC_BUILD_VERSION (Liquid Glass needs sdk >= 26)"
build_version="$(otool -l "${BIN_DIR}/${APP_NAME}" | grep -A4 LC_BUILD_VERSION)"
echo "$build_version"
linked_sdk="$(awk '/ sdk /{print $2}' <<<"$build_version")"
if [[ "$linked_sdk" != "$SDK_VERSION" ]] || (( ${linked_sdk%%.*} < 26 )); then
    echo "error: binary is stamped sdk ${linked_sdk}, expected ${SDK_VERSION} (>= 26)" >&2
    exit 1
fi

echo "==> Assembling ${APP}"
rm -rf "$APP"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "${BIN_DIR}/${APP_NAME}" "${APP}/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "${APP}/Contents/Info.plist"
printf "APPL????" > "${APP}/Contents/PkgInfo"

PLIST="${APP}/Contents/Info.plist"
# Always derive version & build number from git unless explicitly overridden so
# local/dev builds can never silently stamp a stale Info.plist version.
if [[ -z "${VERSION:-}" ]] && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    exact_tag="$(git describe --tags --exact-match --match 'v*' 2>/dev/null || true)"
    dirty_suffix=""
    [[ -n "$(git status --porcelain 2>/dev/null || true)" ]] && dirty_suffix="-dirty"
    if [[ -n "$exact_tag" && -z "$dirty_suffix" ]]; then
        VERSION="${exact_tag#v}"
    elif desc="$(git describe --tags --long --match 'v*' --abbrev=7 2>/dev/null || true)" && [[ -n "$desc" ]]; then
        # e.g. v1.1.0-2-g9b1e4f6 -> 1.1.0-dev.2+9b1e4f6
        base_tag="${desc%-*-g*}"
        rest="${desc#"${base_tag}-"}"
        commits_ahead="${rest%-g*}"
        short_sha="${rest##*-g}"
        VERSION="${base_tag#v}-dev.${commits_ahead}+${short_sha}${dirty_suffix}"
    else
        short_sha="$(git rev-parse --short=7 HEAD 2>/dev/null || echo unknown)"
        VERSION="0.0.0-dev+${short_sha}${dirty_suffix}"
    fi
fi
if [[ -z "${BUILD_NUMBER:-}" ]] && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    BUILD_NUMBER="$(git rev-list --count HEAD)"
fi
[[ -n "${VERSION:-}" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$PLIST"
[[ -n "${BUILD_NUMBER:-}" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "$PLIST"
# Record where this build came from so the in-app updater can git pull and rebuild here.
# Release downloads (RELEASE_BUILD=1) have no source folder on the user's Mac. They record
# which GitHub repo to get new releases from instead.
if [[ "${RELEASE_BUILD:-0}" == "1" ]]; then
    plutil -replace AirbandReleaseRepo -string "${RELEASE_REPO:-Limpingg/Airband}" "$PLIST"
else
    plutil -replace AirbandSourcePath -string "$(pwd)" "$PLIST"
    # And which commit, so the updater can tell when this folder is ahead of the running app.
    if source_commit="$(git rev-parse HEAD 2>/dev/null)"; then
        plutil -replace AirbandSourceCommit -string "$source_commit" "$PLIST"
    fi
fi
echo "==> Stamped version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST"))"

echo "==> Copying native language resources"
for localization in Sources/Airband/Resources/*.lproj; do
    ditto "$localization" "${APP}/Contents/Resources/$(basename "$localization")"
done

if xcrun --find actool >/dev/null 2>&1; then
echo "==> Compiling Resources/AppIcon.icon (Liquid Glass Assets.car + AppIcon.icns fallback)"
# scripts/make-icon.swift regenerates Resources/AppIcon.icon; it's checked in, so builds don't rerun it.
ICON_TMP="$(mktemp -d)"
xcrun actool Resources/AppIcon.icon \
    --compile "${APP}/Contents/Resources" \
    --platform macosx \
    --target-device mac \
    --minimum-deployment-target "$MIN_MACOS" \
    --app-icon AppIcon \
    --output-partial-info-plist "${ICON_TMP}/partial.plist" \
    --errors --warnings --output-format human-readable-text
rm -rf "$ICON_TMP"
for f in Assets.car AppIcon.icns; do
    if [[ ! -s "${APP}/Contents/Resources/${f}" ]]; then
        echo "error: actool didn't produce ${f}" >&2
        exit 1
    fi
done
if ! xcrun assetutil --info "${APP}/Contents/Resources/Assets.car" | grep -q '"AssetType" : "IconImageStack"'; then
    echo "error: Assets.car has no AppIcon icon stack" >&2
    exit 1
fi
if [[ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIconName" "$PLIST")" != "AppIcon" ]]; then
    echo "error: Info.plist CFBundleIconName must be AppIcon" >&2
    exit 1
fi
else
echo "==> actool not found (no full Xcode); building a plain AppIcon.icns with sips + iconutil"
ICON_TMP="$(mktemp -d)"
ICONSET="${ICON_TMP}/AppIcon.iconset"
mkdir -p "$ICONSET"
SRC_PNG="Resources/AppIcon.icon/Assets/aurora.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$SRC_PNG" --out "${ICONSET}/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$SRC_PNG" --out "${ICONSET}/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "${APP}/Contents/Resources/AppIcon.icns"
rm -rf "$ICON_TMP"
fi

echo "==> Signing inside-out with: ${SIGN_IDENTITY}"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    sign=(codesign --force --sign - --timestamp=none)
else
    sign=(codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp)
fi

if [[ "$USE_LOCAL_IDENTITY" == "1" ]]; then
    # Self-signed and local: no hardened runtime, no Apple timestamp server.
    if ! codesign --force --sign "$LOCAL_IDENTITY" --keychain "$LOCAL_KEYCHAIN" --timestamp=none \
            --entitlements "$ENTITLEMENTS" "$APP"; then
        echo "warning: signing with \"${LOCAL_IDENTITY}\" failed; falling back to ad hoc" >&2
        codesign --force --sign - --timestamp=none --entitlements "$ENTITLEMENTS" "$APP"
    fi
else
    "${sign[@]}" --entitlements "$ENTITLEMENTS" "$APP"
fi

codesign --verify --deep --strict --verbose=2 "$APP"

echo "==> Checking entitlements"
ENT_TMP="$(mktemp)"
trap 'rm -f "$ENT_TMP"' EXIT
entitlement() { # <path> <key>: prints the value, or nothing if absent
    codesign -d --entitlements - --xml "$1" >"$ENT_TMP" 2>/dev/null || true
    [[ -s "$ENT_TMP" ]] || return 0
    /usr/libexec/PlistBuddy -c "Print :$2" "$ENT_TMP" 2>/dev/null || true
}
if [[ "${SANDBOX:-0}" == "1" && "$(entitlement "$APP" com.apple.security.app-sandbox)" != "true" ]]; then
    echo "error: SANDBOX=1 but ${APP} isn't sandboxed" >&2
    exit 1
fi
if [[ -n "$(entitlement "$APP" com.apple.security.network.client)" ]]; then
    echo "error: ${APP} must not have com.apple.security.network.client" >&2
    exit 1
fi
if [[ -n "$(entitlement "$APP" com.apple.security.device.bluetooth)" ]]; then
    echo "error: ${APP} must not have com.apple.security.device.bluetooth" >&2
    exit 1
fi
echo "==> Built ${APP}"
