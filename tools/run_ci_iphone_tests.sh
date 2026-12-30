#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mode="${1:?Usage: run_ci_iphone_tests.sh safety|exports output-directory}"
output="${2:?An output directory is required}"
case "$mode" in
  safety)
    scheme=DoseTapUITests
    # The multi-screen work-schedule journeys exceed three minutes on hosted Macs.
    default_time=480
    max_time=480
    tests=(
      DoseTapUITests/DoseTapUITests/testDose1ReviewNoAlarm
      DoseTapUITests/DoseTapUITests/testDose2ConfirmationCancelBackgroundAndExplicitSave
      DoseTapUITests/DoseTapUITests/testDose2ConfirmationFromAlarmScreen
      DoseTapUITests/AlarmReadabilityUITests/testNight
      DoseTapUITests/AlarmReadabilityUITests/testNightLargestText
      DoseTapUITests/AlarmReadabilityUITests/testNightLargestTextCancelReview
      DoseTapUITests/DoseTapUITests/testBedtimeLateNowRequiresFullHoldWithoutWakeAnswer
      DoseTapUITests/DoseTapUITests/testBedtimeLateShortPressAndEarlierHold
      DoseTapUITests/DoseTapUITests/testBedtimeEarlierHandoffPreservesWakeAndRequiresHold
      DoseTapUITests/DoseTapUITests/testBedtimeLateCancelAndMissed
      DoseTapUITests/DoseTapUITests/testBedtimeLateLargeText
      DoseTapUITests/DoseTapUITests/testBedtimeEarlyHoldAndBackgroundCancellation
      DoseTapUITests/DoseTapUITests/testBedtimeNearEarlyNowWithoutWakeAnswer
      DoseTapUITests/DoseTapUITests/testBedtimeNearEarlyHoldPersistsAfterRelaunch
      DoseTapUITests/DoseTapUITests/testBedtimeInWindowReceiptAndExtraHoldCancellation
      DoseTapUITests/DoseTapUITests/testBedtimeSkipConfirmOrCancelWithoutReason
      DoseTapUITests/DoseTapUITests/testWorkWarningContinueKeepsNightAndHidesCompletedAlarm
      DoseTapUITests/DoseTapUITests/testWorkWarningNonworkingExceptionDoesNotRecordDose
      DoseTapUITests/DoseTapUITests/testWorkWarningWakeEditorKeepsSaveVisibleAndDosePending
      DoseTapUITests/DoseTapUITests/testExpiredSessionLaunchDoesNotReenterRepository
      DoseTapUITests/DoseTapUITests/testMissedMorningRestoresTonightWithoutNewDose
      DoseTapUITests/DoseTapUITests/testMissedMorningWorkPlan
      DoseTapUITests/DoseTapUITests/testMissedMorningWorkPlanLargeText
      DoseTapUITests/DoseTapUITests/testMissedMorningWorkShiftHours
      DoseTapUITests/DoseTapUITests/testMissedMorningWorkShiftHoursLargeText
      DoseTapUITests/DoseTapUITests/testWeeklyScheduleSaveReopen
      DoseTapUITests/DoseTapUITests/testWeeklyScheduleLargeText
      DoseTapUITests/DoseTapUITests/testFirstRunReminderLargeText
      DoseTapUITests/DoseTapUITests/testFirstRunReminderLandscape
      DoseTapUITests/DoseTapUITests/testFirstRunSupplyAndAlarm
      DoseTapUITests/DoseTapUITests/testSupplyTrackedQuantityLargeText
      DoseTapUITests/DoseTapUITests/testSupplyTrackedPartialOpeningXXXL
      DoseTapUITests/DoseTapUITests/testHistoryManualQuestionnairesCancelSaveEditAndRestart
      DoseTapUITests/DoseTapUITests/testQuickLogAvailabilityBeforeDose1
      DoseTapUITests/DoseTapUITests/testQuickLogAvailabilityBeforeDose2
      DoseTapUITests/DoseTapUITests/testResetCleanupWarningSurvivesSetupAndRelaunch
      DoseTapUITests/DoseTapUITests/testResetCleanupWarningLargestText
      DoseTapUITests/DoseTapDiaryHistoryUITests/testOriginalDiaryRecordsReopenWithRevisionsAndZero
      DoseTapUITests/DoseTapDiaryHistoryUITests/testManualDaytimeZeroAndCorrectionSurviveRelaunch
      DoseTapUITests/DoseTapUITests/testExcelWorkbookExportPresentsCompletedShareSheet
    ) ;;
  exports)
    scheme=DoseTap
    default_time=180
    max_time=240
    tests=(
      DoseTapTests/Build108UpgradeExportTests/testManualAndScheduledExportsFromBuild108Database
      DoseTapTests/ExportIntegrityTests/test_studioExport_preservesCheckInPayloadsAndInventoryRows
      DoseTapTests/ExportRecordFidelityTests/testConflictingSessionsExportAllSourcesWithoutCombinedSummariesOrRecordChanges
      DoseTapTests/ExportRecordFidelityTests/testMedicationOnlySessionReachesActualArchiveWithStoredFields
      DoseTapTests/ExportRecordFidelityTests/testStoredDosePrecisionSurvivesDashboardTransferAndStudioExport
      DoseTapTests/ExportRecordFidelityTests/testEventIdentityAndProvenanceReachEveryArchiveRepresentation
      DoseTapTests/WHOOPExportStatusTests/testPartialRecoveryPreservesSleepAndFetchEvidenceInProductionArchive
      DoseTapTests/AppleHealthExportMissingnessTests/testBiometricOnlyEvidenceReachesProductionArchiveWithoutSleepClaims
    ) ;;
  *) echo "Unsupported test mode: $mode" >&2; exit 2 ;;
esac
mkdir -p "$output"
output="$(cd "$output" && pwd)"
if [[ -e "$output/tests.xcresult" ]]; then
  echo 'Refusing to overwrite an existing result bundle.' >&2; exit 1
fi
if [[ ! -f ios/DoseTap/Secrets.swift ]]; then
  cp ios/DoseTap/Secrets.template.swift ios/DoseTap/Secrets.swift
fi
if [[ -z "${DT_TEST_DESTINATION:-}" ]]; then
  xcrun simctl list devices available --json > "$output/devices.json"
  simulator="$(python3 - "$output/devices.json" <<'PYTHON'
import json, re, sys
with open(sys.argv[1]) as stream:
    devices = json.load(stream)['devices']
preferred = ['iPhone 17 Pro', 'iPhone 16 Pro', 'iPhone 15 Pro', 'iPhone 14 Pro']
candidates = [(tuple(map(int, re.findall(r'\d+', runtime))), len(preferred) - preferred.index(device['name']) if device['name'] in preferred else 0, device['udid'])
              for runtime, values in devices.items() if 'iOS' in runtime
              for device in values if device.get('isAvailable') and device['name'].startswith('iPhone')]
if not candidates:
    raise SystemExit('No available iPhone simulator')
print(max(candidates)[2])
PYTHON
  )"
  xcrun simctl bootstatus "$simulator" -b
  export DT_TEST_DESTINATION="platform=iOS Simulator,id=$simulator"
fi
args=()
for test in "${tests[@]}"; do args+=("-only-testing:$test"); done
DT_SCHEME="$scheme" tools/dt-test all "${args[@]}" \
  -derivedDataPath "$output/DerivedData" -resultBundlePath "$output/tests.xcresult" \
  -parallel-testing-enabled NO -test-timeouts-enabled YES \
  -default-test-execution-time-allowance "$default_time" -maximum-test-execution-time-allowance "$max_time" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM="" 2>&1 | tee "$output/tests.log"
for test in "${tests[@]}"; do
  method="${test##*/}"
  if ! grep -Eq "Test [Cc]ase .*[^[:alnum:]_]${method}[^[:alnum:]_].* passed" "$output/tests.log"; then
    echo "Required test did not pass: $test" >&2; exit 1
  fi
done
echo "All required $mode tests executed and passed."
