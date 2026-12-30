# DoseTap testing guide

Status: Current test and evidence runbook
Last verified: 2026-09-02

Do not keep an evergreen total in this guide. Test files and parameterized cases change often. Discover and record the count from the exact checkout used for a release or audit.

## Test layers

| Layer | Source | What it proves |
| --- | --- | --- |
| DoseCore unit tests | `Tests/DoseCoreTests/` | Deterministic domain, timing, export, diagnostic, networking utility, and policy behavior |
| iOS unit and integration tests | `ios/DoseTapTests/` | Repository, SQLite, export, HealthKit adapters, notifications, navigation, and app-layer behavior |
| iOS UI tests | `ios/DoseTapUITests/` | Simulator-visible launch and interaction flows |
| DoseTap Studio tests | `macos/DoseTapStudio/Tests/` | Import, validation, identity, insights, recommendation, and export behavior |
| Repository guards | `tools/` and CI workflows | Architecture, mutation boundaries, target membership, secrets, docs, and release configuration |
| Manual acceptance | Simulator and signed devices | Real notifications, Apple Health permissions/data, background behavior, accessibility, and owner-observed parity |

An automated pass cannot replace a signed-device, provider, privacy, or owner-observed gate.

## Discover current coverage

```bash
# Enumerate SwiftPM test cases from the current checkout
swift test list

# List tracked test source files
rg --files Tests ios/DoseTapTests ios/DoseTapUITests macos/DoseTapStudio/Tests

# List Xcode targets and schemes
xcodebuild -list -json -project ios/DoseTap.xcodeproj

# List available simulators before choosing a destination
tools/dt-sim list
```

When reporting a result, include the date, commit or dirty-worktree statement, command, destination, passed/failed/skipped counts, and any untested gate.

## DoseCore

Run from the repository root:

```bash
swift build
swift test
```

Focused examples:

```bash
swift test --filter DoseRegistrationPolicyTests
swift test --filter SessionRolloverRegressionTests
swift test --filter TimeCorrectnessTests
swift test --filter MedicationInventoryForecastTests
swift test --filter DiagnosticLoggerTests
```

## iOS app tests

The repository helper defaults to the simulator name in `tools/dt-common.sh`. If that simulator is not installed, select one reported by `tools/dt-sim list` and override it for the command.

```bash
DT_SIMULATOR_NAME="iPhone 17 Pro" tools/dt-test
DT_SIMULATOR_NAME="iPhone 17 Pro" tools/dt-test all
```

Equivalent direct command:

```bash
xcodebuild test \
  -project ios/DoseTap.xcodeproj \
  -scheme DoseTap \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

Use a destination that exists on the machine running the test. Do not change product behavior merely to accommodate a missing simulator runtime.

The hosted DoseTap scheme runs its unit tests serially with XCTest timeouts enabled. The default allowance is 120 seconds per test, the maximum is 240 seconds, and the job limit is 90 minutes. A timeout fails the check.

For dose clock tests, inject both alarm and notification clients and use an isolated defaults suite. Disabling notifications leaves AlarmKit authorization independent. A shared alarm service can wait for a permission prompt on a fresh runner or schedule a real simulator alarm on an authorized one. Verify the wake deadline on the injected client using the simulated dose time. Keep physical alarm delivery checks separate.

Key app suites currently include storage integration, medication transaction failure injection, session repository behavior, export, Apple Health and API adapters, notifications and timeline, UI state, URL routing, and WHOOP decoding. Discover exact file names rather than copying an old list.

UI launches must explicitly select their content-size category. The main UI
journeys normalize repeated launch arguments to the last requested category and
default to standard Large; a preceding accessibility-size journey must not choose
the next test's layout. Dashboard header checks target the range picker by its
identifier because its accessibility-size presentation is a menu. The
Debug/simulator automatic-night reset fixture also clears the current night's
saved wake override. Its wake-boundary journey verifies that a subsequent fresh
fixture can enter Automatic Night Mode again. These are test-fixture rules, not
changes to saved user schedules or shipping appearance behavior.
Dashboard fixtures also pin their initial appearance to Dark with automatic night
appearance disabled in the launch defaults. A preceding interrupted theme test
must not select the next test's legend. The dedicated Night Mode journey still
switches Dark/Night/Dark through the visible control and checks retained selection.

## DoseTap Studio

```bash
swift test --package-path macos/DoseTapStudio
```

Studio fixtures cover clean, shift-work, missing-data, duplicate-event, and contradictory-data imports. Passing fixtures prove the encoded cases only; they do not prove an owner export is complete or source-correct.

## Apple Watch companion (`DoseTapWatch`)

Build the watchOS target and verify embedding into the iPhone app bundle (without requiring signing):

```bash
xcodebuild build \
  -project ios/DoseTap.xcodeproj \
  -scheme DoseTapWatch \
  -destination 'generic/platform=watchOS Simulator' \
  CODE_SIGNING_ALLOWED=NO

bash tools/check_watch_embedding.sh <built-DoseTap.app> <built-DoseTapStaging.app>
```

Core watch protocol, presentation, validator, session-boundary, cooldown, and queue logic are covered in `Tests/DoseCoreTests/` (`swift test` across default, UTC, and `America/New_York` timezones). iPhone WatchConnectivity routing, idempotency, snapshot building, and channel parity are covered in `ios/DoseTapTests/`. watchOS Simulator UI execution and paired physical watch/iPhone acceptance remain separate runtime and physical gates.

## Documentation and repository guards

For the [version audit gate](../tools/readiness_audit.md), use macOS with full Git history. Test the reader against a disposable Xcode configuration and a fictional audit, then check the current version receipt.

```bash
python3 -B tools/tests/readiness_audit_test.py
bash tools/check_readiness_audit.sh
```

```bash
bash tools/doc_lint.sh
bash tools/ssot_check.sh
bash tools/check_architecture_boundaries.sh
bash tools/check_dose_state_writes.sh
bash tools/check_inventory_state_writes.sh
python3 tools/tests/inventory_state_writes_test.py
bash tools/check_legacy_safety_paths.sh
bash tools/check_companion_targets.sh
bash tools/check_repository_hygiene.sh
```

Run `bash tools/release_preflight.sh` for a release candidate. The tagged form has stricter pin and version requirements.

The inventory guard recognizes the checked, uncapped repository export reader
and the raw dashboard snapshot inside EventStorage's read transaction. Its
isolated rejection fixtures protect against capped export reads, optional or
forced `try`, unreviewed storage access, leaked table names and derived/legacy
sources. Required-call presence and every accessor occurrence use the same
code-only scan, including multiple statements per line. Every executable
`listInventorySnapshots` occurrence in Studio is rejected, including captured
references and comment-separated calls; harmless mentions are ignored. Method references,
unqualified calls and noncanonical accessor spellings are rejected; only direct
ordinary-`try` calls and declarations in the two reviewed storage files are
accepted. This accessor scan excludes line/block comments (including nested
blocks), extended regex literals (`#/.../#`, including multiline and additional
hashes), and string literal contents, including raw and multiline strings. String
interpolation is excluded from required-call presence, but guarded inventory
accessor tokens inside its executable expressions cause an explicit rejection;
move those reads to reviewed standalone statements. Interpolation-like
backslash/hash/parenthesis sequences in extended regexes fail with an explicit
guard-review diagnostic instead of being interpreted as Swift expressions.
Bare slash syntax inside
interpolation (including division or a bare regex) fails with an explicit guard
review diagnostic, even when a real export call is present. Move such expressions
outside interpolation or extend the guard with reviewed coverage; it does not
guess slash/operator semantics. Outside interpolation, only a slash followed by
a space or tab is accepted as an operator; use extended delimiters for regexes.
This lexical check
does not analyze surrounding `do`/`catch` or prove
error propagation. The iOS export and dashboard snapshot tests establish runtime
read-failure propagation, row fidelity and transaction behavior.

## Time and timezone tests

Time-sensitive code must accept an injected clock or timezone where practical. Cover at least:

- exact 150-minute and 240-minute Dose 2 boundaries;
- snooze cutoff and maximum count;
- midnight crossing without session reassignment;
- the 18:00 dosing-night rollover;
- daylight-saving gaps and repeated hours;
- travel or system timezone changes;
- legacy records with offsets but no named timezone;
- process restart after a committed or failed medication action.

Run the SwiftPM suite in more than one environment timezone when changing grouping logic:

```bash
TZ=UTC swift test
TZ=America/New_York swift test
```

## Manual and signed-device acceptance

Use `docs/PRODUCTION_READINESS_CHECKLIST.md` for release gates. At minimum, medication persistence, notification delivery/reconciliation, Apple Health permission states, same-night screen parity, timezone changes, Clear All Data, export/restore, and accessibility need the evidence class named there.

## Documentation result format

Use this form in a dated audit or Plane comment:

```text
Checkout: <commit plus dirty-worktree scope>
Date: <ISO date and timezone>
Command: <exact command>
Destination: <platform, runtime, device or simulator>
Result: <passed, failed, skipped>
Evidence class: <automated, simulator runtime, signed device, external, owner observed>
Open gates: <what this run did not prove>
```


### iPhone safety and Studio CI

The safety job allows up to 480 seconds for each test and 120 minutes for the job. The export fixture job uses a 180-second default and a 240-second maximum per test. The runner checks for a passing result for every requested method, even when Xcode reports success.

Run first-time setup at standard size and at the largest accessibility size. Check the supply and locked-phone alarm links. With notifications off, scroll to the full warning. Confirm that Continue stays disabled until the risk is acknowledged and that the Privacy & Data heading appears at the top of the next step. Repeat in landscape on a phone with a short viewport. Use a disposable installation and leave the daily diary alone.

`ci-safety-studio.yml` runs the separate `DoseTapUITests` scheme for Dose 1 review without an alarm, Dose 2 cancel/background/explicit save, quick-log availability before each dose, and reset-cleanup warning persistence through setup, background/foreground, and restart, followed by explicit acknowledgment at standard and largest accessibility text sizes. The warning is an app-root panel so reset does not depend on a second modal being presented during confirmation dismissal. `tools/run_ci_iphone_tests.sh` requires each selected test to pass, applies execution timeouts, and retains the result bundle. These simulator checks do not establish signed-device alarm delivery or owner-observed acceptance.

The safety job also opens Dose 2 from the alarm screen and checks both Now and
Earlier tonight. It exercises the three-second hold, short releases, background
cancellation, the optional wake answer, large text, and separate skipped and
missed outcomes. Work-night checks cover continuing, changing a single date and
editing the wake time without recording a dose. A relaunch with the same test
database must preserve the prior night without inserting the fixture again.

For DOSETAP-128, use a disposable session with Dose 1 recorded 148 minutes
ago in Night Mode. Verify that releasing after 2.5 seconds shows an interruption
and that a fresh three-second hold records exactly once. Confirm the record
survives relaunch without reseeding. Check the same warning layout and
countdown for Late. Run the coordinator clock tests to verify that crossing
the boundary while a review is open still blocks stale confirmation.
The UI runner requests 3.35 seconds for a full press because a requested
3.0-second touch can arrive slightly short. DoseControlCopyTests checks
the production elapsed-time comparison directly at 2.999 and 3.000 seconds.
The app still requires three seconds.
Rotate a large iPhone to landscape and back during Early review. Keep the
selected wake answer and require a fresh uninterrupted hold. After retrying
Dose 1 alarm setup, change to No alarm and verify the result on Tonight.
Confirm an ordinary Dose 2 entry and check its receipt on Tonight. In the
separate Extra Dose review, drag off the button and wait more than three
seconds. Verify interruption, then use a fresh hold and check the extra
entry receipt without scrolling back. Check Skip in Night Mode. Check the
warning and confirmation controls in Light, Dark and Night modes. Inject a
storage read failure during save in an isolated test diary. Verify the
review still displays the error when Tonight changes to the storage warning.
On a signed test device, verify
VoiceOver opens a separate confirmation, Cancel leaves the diary untouched,
and an interrupted save reports any failure on return. Exercise both
inactive and background while the save resolves. The error must stay
visible until closed. An unused confirmation must expire on inactivity.

Each Dose 2 confirmation journey reuses its own isolated diary across launches.
In the alarm case, the debug simulator exposes a one-time trigger only after
startup reminder reconciliation and scene activation. The test checks that
Dose 2 is pending, triggers the real in-app ringing presenter, opens review
and cancels. This checks the alarm UI without scheduling a system alarm.
The History journey selects a visible section by its measured menu row and
checks the destination heading before scrolling to the saved wake answer.
It uses the existing 240-second History allowance for two cold relaunches.
At accessibility text sizes the questionnaire uses a scrollable section list.
To exercise all six standard menu destinations without a follow-up scroll,
run `DoseTapUITests/DoseTapUITests/testMorningSectionMenuJumps`.

### Weekly work context (DOSETAP-135)

Use a fictional diary. Run `swift test --filter WorkWakeScheduleTests` and
the iPhone `MorningWorkPlanTests` and `ReportedNightContextTests`. Exercise
the last shift before a day off, the first shift after it, an overnight shift,
a dated exception, and a time-zone change between drafting and review.
An old unfinished session must start with no work answer. A saved check-in
must still show its original plan when the recurring week changes.

The iPhone safety suite covers Settings, flexible shift hours, the saved plan
after relaunch, and changing a single check-in. At accessibility sizes verify
that the calendar opens the scrollable weekday list and the Save button never
obscures the field being used. A planned shift alone must leave reported day
type, confirmed attendance, safety answers, doses and alarms unchanged.

The iPhone safety job covers the in-app alarm in Night Mode at standard and maximum text sizes, including blocked Snooze, Stop and large-text review cancellation. Run `DoseTapUITests/AlarmReadabilityUITests` locally for all three themes. The tests check the warning and controls within the alarm scroll area and verify Dose 2 stays pending after restarting without reseeding. Scheduled alarm delivery still needs a physical-device check.

The same iPhone safety job verifies manual daytime authoring against an isolated
file-backed database. It saves an explicit zero through Tonight, saves a
correction from History, then relaunches and reopens both revisions. The
build-108 fixture separately verifies that legacy records can still be opened.

A separate iOS job exercises eight production exporter scenarios covering eleven archives with synthetic records. XCTest archive attachments pass through `tools/export_studio_fixtures.py`, which rejects missing/ambiguous archives, unsafe paths, symlinks, duplicate members and oversized expansion. It supports XCTest's generated attachment names and the exporter's single-folder ZIP layout.

`tools/run_ci_studio_tests.sh` requires all eleven extracted payloads, builds Studio and runs its full suite. The iOS archive, build-108 upgrade, raw-only identity and dose-time precision round trips must pass. The four precision fixtures cover an exact pair and unknown times for Dose 1, Dose 2 or both. The medication, stored-event, WHOOP and Apple Health fixtures also exercise their existing production-archive assertions. The two opt-in native preview tests remain a separate visual review gate.

Local reproduction (choose a fresh output directory for every run):

```bash
bash tools/run_ci_iphone_tests.sh safety .build/ci-safety-local
bash tools/run_ci_iphone_tests.sh exports .build/ci-exports-local
xcrun xcresulttool export attachments --path .build/ci-exports-local/tests.xcresult --output-path .build/ci-attachments-local
python3 tools/verify_build108_upgrade_exports.py .build/ci-attachments-local
python3 tools/export_studio_fixtures.py .build/ci-attachments-local .build/ci-fixtures-local
bash tools/run_ci_studio_tests.sh .build/ci-fixtures-local .build/ci-studio-local
python3 tools/tests/studio_fixtures_test.py
```

Supply preparation UI fixtures start from a cleared synthetic night so a preceding completed-night journey cannot hide the pre-dose controls. This reset is restricted to the simulator test launch path.

Preset UI journeys explicitly select portrait and their intended text size before launch; launch-performance configuration must not leak landscape or a prior accessibility size into the next test class. Weekly-planner test gestures begin above the pinned Save footer, including at maximum text size.
