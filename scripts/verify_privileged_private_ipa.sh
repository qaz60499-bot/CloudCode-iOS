#!/usr/bin/env bash
set -euo pipefail

IPA_PATH="${1:-}"
if [[ -z "$IPA_PATH" || ! -f "$IPA_PATH" ]]; then
  echo "usage: $0 <privileged-private-trollstore-ipa>" >&2
  exit 2
fi

bash scripts/verify_ipa.sh "$IPA_PATH"

ROOT_HELPER_SOURCE_ENTITLEMENTS="Entitlements/CloudCodeRootHelper.entitlements"
for key in \
  'com.apple.springboard.launchapplications' \
  'com.apple.frontboard.launchapplications' \
  'com.apple.backboardd.launchapplications' \
  'com.apple.runningboard.process-state'; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$ROOT_HELPER_SOURCE_ENTITLEMENTS" 2>/dev/null || true)"
  if [[ "$value" != "true" ]]; then
    echo "FAIL: RootHelper source entitlement missing or false: $key" >&2
    exit 12
  fi
done

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
unzip -q "$IPA_PATH" -d "$TMP_DIR"
APP_PATH="$(find "$TMP_DIR/Payload" -maxdepth 1 -type d -name '*.app' -print -quit)"
BOOTSTRAP="$APP_PATH/CloudCode-Provider-Bootstrap.json"
IPA_TOOL="$APP_PATH/CloudCodeIPATool"

if [[ ! -x "$IPA_TOOL" ]] || ! grep -aFq 'cloudcode-ipatool-protocol=1' "$IPA_TOOL"; then
  echo "FAIL: privileged private IPA is missing the pinned CloudCodeIPATool stdin-protocol executable" >&2
  exit 14
fi
if ! lipo -verify_arch arm64 "$IPA_TOOL" >/dev/null 2>&1; then
  echo "FAIL: privileged private IPA CloudCodeIPATool is not arm64" >&2
  exit 15
fi

if [[ ! -f "$BOOTSTRAP" ]]; then
  echo "FAIL: private Provider bootstrap missing from privileged IPA" >&2
  exit 10
fi

python3 - "$BOOTSTRAP" <<'PY'
import hashlib
import json
import re
import sys
from datetime import datetime
from pathlib import Path

path = Path(sys.argv[1])
payload = json.loads(path.read_text(encoding="utf-8"))
if payload.get("schemaVersion") != 1:
    raise SystemExit("FAIL: private bootstrap schemaVersion must be 1")
generated_at = payload.get("generatedAt")
if not isinstance(generated_at, str) or not generated_at:
    raise SystemExit("FAIL: private bootstrap generatedAt missing")
datetime.fromisoformat(generated_at.replace("Z", "+00:00"))
providers = payload.get("providers")
if not isinstance(providers, list) or not providers:
    raise SystemExit("FAIL: private bootstrap has no providers")
provider_ids = set()
key_count = 0
for provider in providers:
    provider_id = provider.get("providerID")
    if not isinstance(provider_id, str) or not provider_id or provider_id in provider_ids:
        raise SystemExit("FAIL: duplicate/invalid providerID in private bootstrap")
    provider_ids.add(provider_id)
    slot_ids = set()
    keys = provider.get("keys")
    if not isinstance(keys, list) or not keys:
        raise SystemExit(f"FAIL: provider {provider_id} has no keys")
    for key in keys:
        slot_id = key.get("slotID")
        secret = key.get("secret")
        fingerprint = key.get("fingerprint")
        if not isinstance(slot_id, str) or not slot_id or slot_id in slot_ids:
            raise SystemExit(f"FAIL: duplicate/invalid slotID for {provider_id}")
        slot_ids.add(slot_id)
        if not isinstance(secret, str) or not secret:
            raise SystemExit(f"FAIL: empty secret for {provider_id}/{slot_id}")
        expected = hashlib.sha256(secret.encode("utf-8")).hexdigest()
        if fingerprint != expected or not re.fullmatch(r"[0-9a-f]{64}", expected):
            raise SystemExit(f"FAIL: fingerprint mismatch for {provider_id}/{slot_id}")
        key_count += 1
print(f"PASS: private bootstrap validated without printing secrets ({len(provider_ids)} providers, {key_count} keys)")
PY

MAIN_EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP_PATH/Info.plist")"
ENTITLEMENTS="$TMP_DIR/privileged-entitlements.plist"
ldid -e "$APP_PATH/$MAIN_EXECUTABLE" > "$ENTITLEMENTS"
plutil -lint "$ENTITLEMENTS" >/dev/null

for key in \
  'com.apple.private.security.no-sandbox' \
  'platform-application' \
  'com.apple.private.security.storage.AppDataContainers' \
  'com.apple.private.persona-mgmt' \
  'com.apple.accessibility.api'; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$ENTITLEMENTS" 2>/dev/null || true)"
  if [[ "$value" != "true" ]]; then
    echo "FAIL: privileged entitlement missing or false: $key" >&2
    exit 11
  fi
done
for vision_iokit_key in \
  'com.apple.security.iokit-user-client-class' \
  'com.apple.security.exception.iokit-user-client-class'; do
  for vision_iokit_class in \
    'AppleJPEGDriverUserClient' \
    'IOSurfaceRootUserClient' \
    'AGXDeviceUserClient'; do
    if ! /usr/libexec/PlistBuddy -c "Print :$vision_iokit_key" "$ENTITLEMENTS" 2>/dev/null | grep -F "$vision_iokit_class" >/dev/null; then
      echo "FAIL: privileged host is missing local-Vision IOKit entitlement $vision_iokit_key: $vision_iokit_class" >&2
      exit 11
    fi
  done
done

for helper_only in \
  'com.apple.multitasking.unlimitedassertions' \
  'com.apple.hid.system.server-access' \
  'com.apple.private.hid.client.event-dispatch' \
  'com.apple.private.hid.client.event-filter' \
  'com.apple.private.hid.client.event-monitor' \
  'com.apple.private.hid.client.service-protected' \
  'com.apple.private.hid.manager.client' \
  'com.apple.QuartzCore.cache-asynchronous' \
  'com.apple.QuartzCore.displayable-context' \
  'com.apple.QuartzCore.global-capture' \
  'com.apple.QuartzCore.secure-capture' \
  'com.apple.QuartzCore.secure-mode' \
  'com.apple.QuartzCore.system-layers' \
  'com.apple.private.IOSurface.protected-access' \
  'com.apple.backboard.client' \
  'com.apple.springboard.launchapplications' \
  'com.apple.frontboard.launchapplications' \
  'com.apple.backboardd.launchapplications' \
  'com.apple.runningboard.process-state'; do
  if /usr/libexec/PlistBuddy -c "Print :$helper_only" "$ENTITLEMENTS" >/dev/null 2>&1; then
    echo "FAIL: GUI-only entitlement leaked onto SwiftUI host: $helper_only" >&2
    exit 11
  fi
done
for banned in \
  'com.apple.private.cs.debugger' \
  'dynamic-codesigning' \
  'com.apple.private.skip-library-validation'; do
  if /usr/libexec/PlistBuddy -c "Print :$banned" "$ENTITLEMENTS" >/dev/null 2>&1; then
    echo "FAIL: TrollStore launch-crashing entitlement present on main executable: $banned" >&2
    exit 11
  fi
done

test "$(/usr/libexec/PlistBuddy -c 'Print :application-identifier' "$ENTITLEMENTS")" = 'TROLLTROLL.*'
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.developer.team-identifier' "$ENTITLEMENTS")" = 'TROLLTROLL'
/usr/libexec/PlistBuddy -c 'Print :keychain-access-groups:0' "$ENTITLEMENTS" | grep -F 'TROLLTROLL.*' >/dev/null
/usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups' "$ENTITLEMENTS" | grep -F 'group.com.cloudcode.ios.share' >/dev/null

SHARE_APPEX="$APP_PATH/PlugIns/CloudCodeShareExtension.appex"
SHARE_INFO="$SHARE_APPEX/Info.plist"
SHARE_EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$SHARE_INFO")"
test -f "$SHARE_APPEX/$SHARE_EXECUTABLE"
codesign --verify "$SHARE_APPEX"
SHARE_ENTITLEMENTS="$TMP_DIR/share-extension-entitlements.plist"
codesign -d --entitlements :- "$SHARE_APPEX" > "$SHARE_ENTITLEMENTS" 2>/dev/null
plutil -lint "$SHARE_ENTITLEMENTS" >/dev/null
test "$(/usr/libexec/PlistBuddy -c 'Print :application-identifier' "$SHARE_ENTITLEMENTS")" = 'TROLLTROLL.*'
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.developer.team-identifier' "$SHARE_ENTITLEMENTS")" = 'TROLLTROLL'
/usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups' "$SHARE_ENTITLEMENTS" | grep -F 'group.com.cloudcode.ios.share' >/dev/null

HELPER="$APP_PATH/CloudCodeRootHelper"
VISION_HELPER="$APP_PATH/CloudCodeVisionHelper"
test -f "$HELPER"
test -f "$VISION_HELPER"
if ! lipo -info "$VISION_HELPER" | grep -q 'arm64'; then
  echo "FAIL: CloudCodeVisionHelper does not contain arm64" >&2
  exit 12
fi
if ! strings "$VISION_HELPER" | grep -Fq 'cloudcode-vision-helper-protocol=1'; then
  echo "FAIL: CloudCodeVisionHelper protocol marker missing" >&2
  exit 12
fi
VISION_ENTITLEMENTS="$TMP_DIR/vision-helper-entitlements.plist"
ldid -e "$VISION_HELPER" > "$VISION_ENTITLEMENTS"
plutil -lint "$VISION_ENTITLEMENTS" >/dev/null
for required_vision_entitlement in \
  'get-task-allow' \
  'com.apple.private.security.no-sandbox' \
  'platform-application' \
  'com.apple.private.security.storage.AppDataContainers'; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$required_vision_entitlement" "$VISION_ENTITLEMENTS" 2>/dev/null || true)"
  if [[ "$value" != "true" ]]; then
    echo "FAIL: Vision helper System-app execution entitlement missing or false: $required_vision_entitlement" >&2
    exit 12
  fi
done
test "$(/usr/libexec/PlistBuddy -c 'Print :application-identifier' "$VISION_ENTITLEMENTS")" = 'TROLLTROLL.*'
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.developer.team-identifier' "$VISION_ENTITLEMENTS")" = 'TROLLTROLL'
vision_container_required="$(/usr/libexec/PlistBuddy -c 'Print :com.apple.private.security.container-required' "$VISION_ENTITLEMENTS" 2>/dev/null || true)"
if [[ "$vision_container_required" != "false" ]]; then
  echo "FAIL: Vision helper must remain a no-container mobile child" >&2
  exit 12
fi
for forbidden_vision_entitlement in 'com.apple.private.persona-mgmt' 'com.apple.accessibility.api' 'com.apple.private.hid.client.event-dispatch'; do
  if /usr/libexec/PlistBuddy -c "Print :$forbidden_vision_entitlement" "$VISION_ENTITLEMENTS" >/dev/null 2>&1; then
    echo "FAIL: Vision helper unexpectedly carries root/AX/HID entitlement: $forbidden_vision_entitlement" >&2
    exit 12
  fi
done
for vision_iokit_key in 'com.apple.security.iokit-user-client-class' 'com.apple.security.exception.iokit-user-client-class'; do
  for vision_iokit_class in 'AppleJPEGDriverUserClient' 'IOSurfaceRootUserClient' 'AGXDeviceUserClient'; do
    if ! /usr/libexec/PlistBuddy -c "Print :$vision_iokit_key" "$VISION_ENTITLEMENTS" 2>/dev/null | grep -F "$vision_iokit_class" >/dev/null; then
      echo "FAIL: lightweight Vision helper is missing IOKit client $vision_iokit_key: $vision_iokit_class" >&2
      exit 12
    fi
  done
done
codesign --verify "$VISION_HELPER"
VISION_CODESIGN_ENTITLEMENTS="$TMP_DIR/vision-helper-codesign-entitlements.plist"
codesign -d --entitlements :- "$VISION_HELPER" > "$VISION_CODESIGN_ENTITLEMENTS" 2>/dev/null
plutil -lint "$VISION_CODESIGN_ENTITLEMENTS" >/dev/null
for required_vision_entitlement in 'get-task-allow' 'com.apple.private.security.no-sandbox' 'platform-application' 'com.apple.private.security.storage.AppDataContainers'; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$required_vision_entitlement" "$VISION_CODESIGN_ENTITLEMENTS" 2>/dev/null || true)"
  if [[ "$value" != "true" ]]; then
    echo "FAIL: final Vision helper code signature entitlement missing or false: $required_vision_entitlement" >&2
    exit 12
  fi
done
for vision_iokit_key in 'com.apple.security.iokit-user-client-class' 'com.apple.security.exception.iokit-user-client-class'; do
  for vision_iokit_class in 'AppleJPEGDriverUserClient' 'IOSurfaceRootUserClient' 'AGXDeviceUserClient'; do
    if ! /usr/libexec/PlistBuddy -c "Print :$vision_iokit_key" "$VISION_CODESIGN_ENTITLEMENTS" 2>/dev/null | grep -F "$vision_iokit_class" >/dev/null; then
      echo "FAIL: final Vision helper code signature is missing IOKit client $vision_iokit_key: $vision_iokit_class" >&2
      exit 12
    fi
  done
done
HELPER_ENTITLEMENTS="$TMP_DIR/root-helper-entitlements.plist"
ldid -e "$HELPER" > "$HELPER_ENTITLEMENTS"
plutil -lint "$HELPER_ENTITLEMENTS" >/dev/null
HELPER_CODESIGN_ENTITLEMENTS="$TMP_DIR/root-helper-codesign-entitlements.plist"
codesign -d --entitlements :- "$HELPER" > "$HELPER_CODESIGN_ENTITLEMENTS" 2>/dev/null
plutil -lint "$HELPER_CODESIGN_ENTITLEMENTS" >/dev/null
# The helper keeps HID/capture privileges isolated. Build 121 intentionally shares only
# com.apple.accessibility.api with the System-app host so semantic AX reads do not depend on an
# anonymous one-shot helper identity.
for key in \
  'com.apple.private.security.no-sandbox' \
  'platform-application' \
  'com.apple.private.security.storage.AppDataContainers' \
  'com.apple.private.security.storage.AppBundles' \
  'com.apple.private.security.container-manager' \
  'com.apple.private.MobileContainerManager.allowed' \
  'com.apple.private.coreservices.canmaplsdatabase' \
  'com.apple.lsapplicationworkspace.rebuildappdatabases' \
  'com.apple.private.security.storage-exempt.heritable' \
  'com.apple.private.MobileInstallationHelperService.InstallDaemonOpsEnabled' \
  'com.apple.private.MobileInstallationHelperService.allowed' \
  'com.apple.private.uninstall.deletion' \
  'com.apple.private.persona-mgmt' \
  'com.apple.multitasking.unlimitedassertions' \
  'com.apple.hid.system.server-access' \
  'com.apple.hid.system.user-access-service' \
  'com.apple.private.hid.client.event-dispatch' \
  'com.apple.private.hid.client.event-filter' \
  'com.apple.private.hid.client.event-monitor' \
  'com.apple.private.hid.client.service-protected' \
  'com.apple.private.hid.manager.client' \
  'com.apple.accessibility.api' \
  'com.apple.QuartzCore.cache-asynchronous' \
  'com.apple.QuartzCore.displayable-context' \
  'com.apple.QuartzCore.global-capture' \
  'com.apple.QuartzCore.secure-capture' \
  'com.apple.QuartzCore.secure-mode' \
  'com.apple.QuartzCore.system-layers' \
  'com.apple.private.IOSurface.protected-access' \
  'com.apple.backboard.client' \
  'com.apple.springboard.launchapplications' \
  'com.apple.frontboard.launchapplications' \
  'com.apple.backboardd.launchapplications' \
  'com.apple.runningboard.process-state'; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$HELPER_ENTITLEMENTS" 2>/dev/null || true)"
  if [[ "$value" != "true" ]]; then
    echo "FAIL: root helper entitlement missing or false: $key" >&2
    exit 12
  fi
done
# Independently inspect the final embedded code signature with Apple's codesign tool. This catches
# packaging/signing drift that a source entitlement plist check alone cannot detect.
for key in \
  'com.apple.private.hid.client.event-dispatch' \
  'com.apple.private.hid.client.event-filter' \
  'com.apple.private.hid.client.event-monitor' \
  'com.apple.private.hid.client.service-protected' \
  'com.apple.private.hid.manager.client' \
  'com.apple.QuartzCore.global-capture' \
  'com.apple.private.IOSurface.protected-access' \
  'com.apple.springboard.launchapplications' \
  'com.apple.frontboard.launchapplications' \
  'com.apple.backboardd.launchapplications' \
  'com.apple.runningboard.process-state'; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$HELPER_CODESIGN_ENTITLEMENTS" 2>/dev/null || true)"
  if [[ "$value" != "true" ]]; then
    echo "FAIL: final root helper code signature entitlement missing or false: $key" >&2
    exit 12
  fi
done
container_required="$(/usr/libexec/PlistBuddy -c 'Print :com.apple.private.security.container-required' "$HELPER_ENTITLEMENTS" 2>/dev/null || true)"
if [[ "$container_required" != "false" ]]; then
  echo "FAIL: root helper entitlement missing or not false: com.apple.private.security.container-required" >&2
  exit 12
fi
for uninstall_spi in 'UninstallForLaunchServices' 'Uninstall'; do
  if ! /usr/libexec/PlistBuddy -c 'Print :com.apple.private.mobileinstall.allowedSPI' "$HELPER_ENTITLEMENTS" 2>/dev/null | grep -F "$uninstall_spi" >/dev/null; then
    echo "FAIL: root helper MobileInstallation SPI entitlement missing: $uninstall_spi" >&2
    exit 12
  fi
done
for iokit_key in \
  'com.apple.security.iokit-user-client-class' \
  'com.apple.security.exception.iokit-user-client-class'; do
  for iokit_class in \
    'IOSurfaceRootUserClient' \
    'IOSurfaceAcceleratorClient' \
    'IOHIDEventServiceFastPathUserClient' \
    'IOHIDLibUserClient' \
    'IOAccelDevice' \
    'IOAccelDevice2' \
    'IOAccelSharedUserClient' \
    'IOAccelSharedUserClient2' \
    'AGXDeviceUserClient'; do
    if ! /usr/libexec/PlistBuddy -c "Print :$iokit_key" "$HELPER_ENTITLEMENTS" 2>/dev/null | grep -F "$iokit_class" >/dev/null; then
      echo "FAIL: root helper IOKit entitlement missing: $iokit_key -> $iokit_class" >&2
      exit 12
    fi
  done
done
for iokit_key in \
  'com.apple.security.iokit-user-client-class' \
  'com.apple.security.exception.iokit-user-client-class'; do
  if ! /usr/libexec/PlistBuddy -c "Print :$iokit_key" "$HELPER_CODESIGN_ENTITLEMENTS" 2>/dev/null | grep -F 'IOSurfaceAcceleratorClient' >/dev/null; then
    echo "FAIL: final root helper code signature is missing $iokit_key -> IOSurfaceAcceleratorClient" >&2
    exit 12
  fi
done
for banned in \
  'com.apple.private.cs.debugger' \
  'dynamic-codesigning' \
  'com.apple.private.skip-library-validation'; do
  if /usr/libexec/PlistBuddy -c "Print :$banned" "$HELPER_ENTITLEMENTS" >/dev/null 2>&1; then
    echo "FAIL: TrollStore launch-crashing entitlement present on root helper: $banned" >&2
    exit 12
  fi
done

echo "PASS: privileged TrollStore host entitlement set matches the device-compatible no-sandbox/platform/container profile"
echo "SECURITY: this IPA contains private Provider credentials and privileged entitlements; use only on the user's own TrollStore test device"
echo "NOTE: entitlement presence does not prove device runtime support; capability probes must still verify each operation on-device."
