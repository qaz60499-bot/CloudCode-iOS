#!/usr/bin/env bash
# Reuse the device app that passed the same CI run. No provider/key inputs exist.
set -euo pipefail
APP_PATH="${1:?usage: package_trollstore_ipa.sh <device.app> <source-sha> <run-id>}"
SOURCE_SHA="${2:?source SHA required}"
SOURCE_RUN_ID="${3:?source run ID required}"
test -d "$APP_PATH"
test "$(git rev-parse HEAD)" = "$SOURCE_SHA"
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
mkdir -p "$STAGING/Payload" build/delivery
ditto "$APP_PATH" "$STAGING/Payload/CloudCode.app"
APP="$STAGING/Payload/CloudCode.app"
while IFS= read -r dylib; do ldid -S "$dylib"; done < <(find "$APP" -type f -name '*.dylib' -print)
while IFS= read -r framework; do
  executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$framework/Info.plist")"
  ldid -S "$framework/$executable"
done < <(find "$APP" -type d -name '*.framework' -print)
SHARE="$APP/PlugIns/CloudCodeShareExtension.appex"
SHARE_EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$SHARE/Info.plist")"
ldid -SEntitlements/TrollStoreFallback.entitlements "$SHARE/$SHARE_EXECUTABLE"
codesign --force --sign - --entitlements Entitlements/TrollStoreFallback.entitlements "$SHARE"
for helper in CloudCodeRootHelper CloudCodeVisionHelper; do
  ldid -S"Entitlements/$helper.entitlements" "$APP/$helper"
  # Normalize helper entitlements for Apple's Security.framework/TrollStore reader.
  codesign --force --sign - --entitlements "Entitlements/$helper.entitlements" "$APP/$helper"
done
MAIN="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist")"
ldid -SEntitlements/TrollStore.entitlements "$APP/$MAIN"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist")"
IPA="$PWD/build/delivery/CloudCode-iOS-TrollStore-PRIVILEGED-${VERSION}-build${BUILD}.ipa"
(cd "$STAGING" && zip -qry "$IPA" Payload)
bash scripts/verify_privileged_private_ipa.sh "$IPA"
python3 scripts/ipa_delivery.py manifest "$IPA" --source-sha "$SOURCE_SHA" --build "$BUILD" --run-id "$SOURCE_RUN_ID"
echo "IPA_PACKAGE_VERIFIED: build=$BUILD source=$SOURCE_SHA (device installation/runtime still requires device validation)"
