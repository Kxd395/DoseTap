#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <DoseTap.app> [<DoseTapStaging.app>]" >&2
  exit 2
fi

IOS_APP="$1"
STAGING_APP="${2:-}"

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

read_plist_key() {
  local plist="$1"
  local key="$2"
  /usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null || true
}

[[ -d "$IOS_APP" ]] || fail "iPhone app bundle not found: $IOS_APP"
IOS_PLIST="$IOS_APP/Info.plist"
[[ -f "$IOS_PLIST" ]] || fail "iPhone Info.plist missing: $IOS_PLIST"

WATCH_APP="$IOS_APP/Watch/DoseTapWatch.app"
[[ -d "$WATCH_APP" ]] || fail "Embedded watch app missing: $WATCH_APP"
WATCH_PLIST="$WATCH_APP/Info.plist"
[[ -f "$WATCH_PLIST" ]] || fail "Watch Info.plist missing: $WATCH_PLIST"

watch_bundle_id="$(read_plist_key "$WATCH_PLIST" CFBundleIdentifier)"
watch_companion_id="$(read_plist_key "$WATCH_PLIST" WKCompanionAppBundleIdentifier)"
watch_wk_app="$(read_plist_key "$WATCH_PLIST" WKApplication)"
watch_min_os="$(read_plist_key "$WATCH_PLIST" MinimumOSVersion)"
watch_short_ver="$(read_plist_key "$WATCH_PLIST" CFBundleShortVersionString)"
watch_build_ver="$(read_plist_key "$WATCH_PLIST" CFBundleVersion)"

ios_short_ver="$(read_plist_key "$IOS_PLIST" CFBundleShortVersionString)"
ios_build_ver="$(read_plist_key "$IOS_PLIST" CFBundleVersion)"

[[ "$watch_bundle_id" == "com.dosetap.ios.watchkitapp" ]] || fail "Watch CFBundleIdentifier='$watch_bundle_id' (expected com.dosetap.ios.watchkitapp)"
[[ "$watch_companion_id" == "com.dosetap.ios" ]] || fail "Watch WKCompanionAppBundleIdentifier='$watch_companion_id' (expected com.dosetap.ios)"
[[ "$watch_wk_app" == "true" ]] || fail "Watch WKApplication='$watch_wk_app' (expected true)"
[[ "$watch_min_os" == "10.0" ]] || fail "Watch MinimumOSVersion='$watch_min_os' (expected 10.0)"
[[ -n "$ios_short_ver" && "$watch_short_ver" == "$ios_short_ver" ]] || fail "Version mismatch: watch='$watch_short_ver' ios='$ios_short_ver'"
[[ -n "$ios_build_ver" && "$watch_build_ver" == "$ios_build_ver" ]] || fail "Build mismatch: watch='$watch_build_ver' ios='$ios_build_ver'"

# The shared package must not pull the phone-only diagnostic file scanner into
# the companion. Debug builds may put the Swift code in a separate dylib.
for bundle in "$IOS_APP" "$WATCH_APP"; do
  plutil -lint "$bundle/PrivacyInfo.xcprivacy" >/dev/null || fail "Invalid or missing privacy manifest in $(basename "$bundle")"
done
watch_executable="$(read_plist_key "$WATCH_PLIST" CFBundleExecutable)"
[[ -n "$watch_executable" && -f "$WATCH_APP/$watch_executable" ]] || fail "Watch executable missing"
for binary in "$WATCH_APP/$watch_executable" "$WATCH_APP/$watch_executable.debug.dylib"; do
  [[ -f "$binary" ]] || continue
  imports="$(xcrun nm -u "$binary")" || fail "Unable to inspect Watch imports"
  if grep -Eq '(_NSURLContentModificationDateKey|_NSURLCreationDateKey|_lstat)$' <<<"$imports"; then
    fail "Unexpected file metadata APIs in the Watch companion. Check target membership and privacy declarations."
  fi
done

if [[ -d "$WATCH_APP/PlugIns" ]] && find "$WATCH_APP/PlugIns" -maxdepth 1 -name '*.appex' | grep -q .; then
  fail "Unexpected .appex extension inside DoseTapWatch.app/PlugIns (complications are deferred)"
fi

if [[ -n "$STAGING_APP" ]]; then
  [[ -d "$STAGING_APP" ]] || fail "Staging app bundle not found: $STAGING_APP"
  [[ ! -e "$STAGING_APP/Watch" ]] || fail "DoseTapStaging.app must not contain Watch/"
fi

printf 'Watch embedding verified: %s (%s %s) embedded in %s\n' \
  "$watch_bundle_id" "$watch_short_ver" "$watch_build_ver" "$(basename "$IOS_APP")"
