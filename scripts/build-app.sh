#!/usr/bin/env bash
# Builds dist/Airband.app (local, no auto updater): release binary, the
# Liquid Glass icon (Assets.car + AppIcon.icns),
# and an inside-out code signature (no --deep).
#
# Environment:
#   DEVELOPER_DIR   Xcode to build with (default: /Applications/Xcode.app/Contents/Developer)
#   VERSION         CFBundleShortVersionString (default: value in Resources/Info.plist)
#   BUILD_NUMBER    CFBundleVersion (default: value in Resources/Info.plist)
#   SIGN_IDENTITY   codesign identity; "-" for ad-hoc (default).
#   SANDBOX=1       sign with App Sandbox and no network entitlement, so macOS
#                   itself blocks every network connection from the app.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="Airband"
DIST="dist"
APP="${DIST}/${APP_NAME}.app"
ENTITLEMENTS="Resources/Airband.entitlements"
[[ "${SANDBOX:-0}" == "1" ]] && ENTITLEMENTS="Resources/Airband.sandboxed.entitlements"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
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
[[ -n "${VERSION:-}" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$PLIST"
[[ -n "${BUILD_NUMBER:-}" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "$PLIST"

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

echo "==> Signing inside-out with: ${SIGN_IDENTITY}"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    sign=(codesign --force --sign - --timestamp=none)
else
    sign=(codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp)
fi

"${sign[@]}" --entitlements "$ENTITLEMENTS" "$APP"

codesign --verify --deep --strict --verbose=2 "$APP"
echo "==> Built ${APP}"
