#!/bin/bash
# Only used inside the isolated iPhone-only target. Network builds keep the pin phase.
set -euo pipefail
[[ "$CONFIGURATION" == Release && " $SWIFT_ACTIVE_COMPILATION_CONDITIONS " == *" DOSETAP_IPHONE_ONLY "* ]] || exit 1
[[ " $SWIFT_ACTIVE_COMPILATION_CONDITIONS " != *" DEBUG "* && -z "${DOSETAP_CERT_PINS:-}" ]] || exit 1
manifest=$SCRIPT_INPUT_FILE_1
plist=$SCRIPT_INPUT_FILE_2
[[ -s "$manifest" && -s "$plist" ]] || exit 1
if grep -Eq 'APIClient|CertificatePinning|DoseTapNearby|ios/DashboardShared|\.package\(|\.binaryTarget\(' "$manifest"; then
  echo "error: Unexpected network input in iPhone package"
  exit 1
else
  [[ $? == 1 ]] || exit 1
fi
/usr/bin/plutil -lint "$plist" >/dev/null
for key in NSHealthShareUsageDescription NSHealthUpdateUsageDescription; do
  [[ -n "$(/usr/bin/plutil -extract "$key" raw -expect string -o - "$plist")" ]] || exit 1
done
for key in DOSETAP_CERT_PINS NSLocalNetworkUsageDescription NSBonjourServices NSAppTransportSecurity; do
  if /usr/bin/plutil -extract "$key" xml1 -o - "$plist" >/dev/null 2>&1; then
    echo "error: Unexpected network configuration in iPhone package"
    exit 1
  fi
done
[[ "$(/usr/bin/plutil -extract ITSAppUsesNonExemptEncryption raw -o - "$plist")" == false ]] || exit 1
