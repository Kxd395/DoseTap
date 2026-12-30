# Changelog

All notable changes to DoseTap will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### 0.5.5 (126) Early and late Dose 2 recording

- Tonight uses the same orange review button, timing warning and three-second countdown for an early or late diary entry. A full hold counts even when the finger lifts at the three-second mark. An interrupted hold shows that nothing was saved. A confirmed entry shows its receipt on Tonight.
- The regular Dose 2 confirmation also shows a receipt. Skip has clearer text in Night Mode. Dragging off the Extra Dose button cancels its hold, and VoiceOver asks for confirmation before saving.

### 0.5.5 (125) iPhone release details

- Setup opens each step at the top. At larger text sizes and in landscape, reminder warnings and navigation buttons scroll with the rest of the page.
- An explicit final wake can open Morning Check-In when Dose 1 was recorded with an unknown time. A wake before a confirmed later Dose 1 still leaves that session active.
- Made both DailyMed links easier to tap and explained what happens when the browser opens. Added checks for the exact public label and the owner's copyright credit in the iPhone package.

### 0.5.5 (124) Prescribing information

- Last food and Amounts & preparations now open the same XYWAV label on DailyMed. The link sends no diary information. Recording, reminders and work schedules are unchanged.

### 0.5.5 (123) Morning work schedule

- Set recurring workdays and optional shift hours in Settings under Weekly Schedule. Choose whether Morning Check-In shows the first shift and first day or night off separately.
- Change a planned shift, clear the work details or use the saved plan for one check-in. The weekly schedule stays the same.
- Use Work Day/Night and Off Day/Night for people with daytime, nighttime and changing shifts. A saved plan never records attendance, symptoms or safety answers.

### 0.5.4 (122) iPhone TestFlight candidate

- Keep Tonight useful between the morning cutoff and 6 PM. Finish a missed check-in against its original night, review recorded times, prepare for the upcoming night, and use bottle tracking, daytime records and weekly insights without starting another dose record.
- Save a late morning check-in and both session statuses together. Keep the original end time and block duplicate, stale or ambiguous submissions.
- Keep the bottle form steady when the ten-second quick Undo expires. Later taps ask for confirmation.
- Enter medication choices, preparation amounts, stock and prescription details explicitly. A forecast requires confirmed supply and an effective plan. Calendar reminders are available without an estimate.
- Keep saved diary records available on the phone. The iPhone Store edition requests exclusion from iOS device backup and explains recovery with a separate passphrase-protected file. Developer builds keep the original diary backup policy.
- Restrict the Store package to the iPhone. Defer the Watch companion, Nearby iPad transfer, remote API clients, cloud sync and scheduled exports. Keep manual clinician reports and local Apple Health reads.
- Protect temporary exports and restore files. Check the iPhone archive for unexpected network clients, entitlements and permissions before distribution.
- Confirm Wake Up before ending a night. Verify that its reminders have stopped and report any remaining uncertainty. Turning off Dose Notifications keeps the separate AlarmKit wake available.
- Keep a wake logged before Dose 1 in History without ending the later night. Deleting a wake updates Tonight and preserves any earlier eligible wake. Failed deletions leave the night intact.
- Apply corrections to the active night's final wake from History. Verify cancellation after a saved wake and prompt people to check reminders if they remove it. Keep a wake that follows a backdated Dose 1.
- Recheck final wake when Dose 1 is corrected or changed to skipped. Tonight and History route final wake edits and removals through the same review. If alarm cancellation cannot be verified, the warning stays visible even after editing a dose.
- Keep alarm warnings visible in Morning Check-In. Verify alarm and notification removal after a History correction. A first dose with an unknown time can no longer hide an evening wake. Duplicate cleanup leaves final wakes for the History editor.
- Restore Undo for Dose 2 on the offline iPhone edition. When a cloud deletion queue is enabled, a failed queue write still prevents local deletion.
- Show the bottle opening choices in full-height rows from Extra Large text upward. The initial bottle condition remains unselected until the user chooses it.
- Show unconfirmed alarm cancellation in Tonight, including after a Siri wake or a restart. Retry checks for the same night and can only cancel alerts.
- Keep the working Theme selector and direct users to iPhone contrast settings. Sound and haptics stay available when Dose Notifications are off. Turning notifications back on checks the current night and respects No alarm.
- Keep existing automatic refill reminders if dose history cannot be read. Explain missing estimates and offer a retry even before the first reminder is set.

### 0.5.3 (121) iPhone review candidate

- Enter each prescribed amount independently in Pre-Sleep. Both fields start empty. DoseTap retains saved plans and keeps them separate from actual amounts.
- Prepare an iPhone-only archive without the Watch companion or its connectivity bridge. The regular development build retains the paired Watch configuration.

### 0.5.2 (120) Wave 2D candidate

- Keep the in-app Dose 2 alarm readable in Night Mode and let the warning and controls scroll at large text sizes.
- Keep the optional wake question on the Dose 2 screen. Move timing reasons and notes to Morning Check-In. Early and late records require a three-second hold or a separate accessibility confirmation for an already taken dose.
- Choose Now or Earlier tonight and review work-night limits on the same screen. A missed dose stays separate from a dose taken at an uncertain time.
- Keep unknown times out of timing guidance, sleep comparisons and report intervals. Check the current night and prior entries again before committing a change or undo.
- Validate encrypted restores and retain recovery evidence through interrupted replacements. Keep the Watch companion embedded with the iPhone app.
- Reject encrypted backups over the 100 MiB restore limit before replacing an existing file or reporting success.
- Keep verified snoozes and future warning times when editing only a dose amount. Recover interrupted Undo requests before cleaning up reminders.
- Jump from the morning menu to Dose review or Morning functioning. Keep the save action visible at large text sizes and preserve existing notes when changing other answers.
- Prepare a physician report against the selected cutoff even when the clock advances. Show visit questions near the start of the saved preview.

### 0.4.19 (21) — manual history records

- Add and correct full pre-sleep and morning questionnaires for the selected past night. Preserve prior answers and separate occurrence time from submission time; questionnaire saves never log a dose or close the active night.
- Add a visible History Add / Correct editor for missing nights, Dose 1, Dose 2, missed outcomes, extra doses, and past sleep events. Existing pencil controls open the same editor.
- Preserve original medication records and correction chains; removing an erroneous entry does not mark it skipped. Reject future, contradictory, duplicate, ambiguous, and stale writes.
- Include medication event provenance in CSV, preserve sleep notes/colors, and separate committed history from alarm-reconciliation warnings.
- Local/simulator evidence does not authorize signed-device deployment or release. Integration remains on hold for the separately tracked gates.

### 0.4.18 (20) — integration-audit build

- Require a separate, single-use, session-bound confirmation before an ordinary Dose 2 record. Initial taps, deep links, Flic actions, canceled prompts, and backgrounded confirmations cannot save it.
- Capture Dose 2 at confirmation time and recheck timing, session identity, and work warnings; keep late historical entry separate. Correct the Dose 2 alarm screen's misleading morning-check-in wording.
- Serialize Dose 2 wake-alarm updates so an overlapping request cannot let stale cleanup remove a newer verified AlarmKit alarm.
- Enforce the supply-backup byte limit against bytes actually read, including file-provider imports with missing or stale size metadata.
- Cap imported supply reminder and bottle-history collections and add regression coverage for both boundaries.
- Keep release approval separate from merge readiness; signed-device, owner, provider, privacy, and credential-revocation gates remain open.

### 0.4.17 (19) — dashboard parity build

- Restore the requested build-14 metric summaries and section-color hierarchy without restoring obsolete calculations.
- Preserve unavailable provider values as unavailable instead of rendering synthetic zeroes.
- Retain corrected source, denominator, and missingness semantics from the analytics audit.

### 0.4.16 (18) — dashboard visibility build

- Show the full analytics dashboard by default with explicit prerequisites and data-coverage explanations.
- Preserve source and section filters while keeping unavailable cards visible and accurately labeled.

### 0.4.15 (17) — analytics-correction build

- Correct civil-date ranges, dose-outcome denominators, source selection, and screen-time cohort handling.
- Read canonical local history, validate imported sleep samples, and keep unanswered observations missing.
- Add focused dashboard audit tests and simulator evidence for representative, empty, sparse, and accessibility-size states.

### 0.4.14 (16) — local device-validation build

- Place Pre-Sleep Check directly before the nightly dose action.
- Show a compact Wake by summary on Tonight; edit the nightly override inside Pre-Sleep Check without changing Typical Week.
- Remove the duplicate Tonight bottle button and label the overnight reminder Dose 2 alarm.

### 0.4.13 (15) — local device-validation build

- Add manual received-date-plus-21-day reminders and independent bottle-opening history.
- Put optional bottle recording first in Pre-Sleep Check, before the scheduled Wake by summary; preserve other remembered answers including notes.
- Use verified AlarmKit scheduling on iOS 26+ for Dose 2 alarms, with a separate alarm setup/test screen.
- Distinguish this build from the preserved 0.4.12 (14) checkout. Physical-device acceptance and release remain pending.

## [0.4.12] - 2026-06-17

### Fixed

- Hardened WHOOP OAuth and token refresh handling:
  - Generate WHOOP OAuth `state` as an 8-character URL-safe value to match the current WHOOP docs.
  - Serialize refresh-token requests so concurrent API calls cannot race a rotating refresh token and disconnect WHOOP.
  - Include `scope=offline` in WHOOP refresh-token requests.
  - Make the WHOOP Settings credential gate read current secure config instead of a stale view-init snapshot.

### Changed

- Bumped `DoseTap` and `DoseTapStaging` to version `0.4.12` build `14`.

## [0.4.11] - 2026-06-16

### Fixed

- Hardened external dose command paths:
  - Flic dose, snooze, and skip actions now enter the coordinator with an explicit `.flic` registration surface.
  - Deep-link dose, snooze, and skip actions now enter the coordinator with an explicit `.deepLink` registration surface.
  - Notification snooze now enters the coordinator with an explicit `.notificationAction` registration surface.
  - Added regressions proving Flic/deep-link late Dose 2 and after-skip Dose 2 require confirmation and do not write Dose 2 directly.
  - Added a regression proving confirmed after-skip correction writes Dose 2 and clears the skip marker.

### Changed

- Bumped `DoseTap` and `DoseTapStaging` to version `0.4.11` build `13`.

## [0.4.10] - 2026-06-13

### Fixed

- Fixed WHOOP collection fetches to follow `next_token` pagination for sleep, recovery, cycle, and heart-rate date ranges.
- Updated stale WHOOP integration docs so architecture/readiness notes match the live data path and `dosetap://whoop/callback`.

### Changed

- Bumped `DoseTap` and `DoseTapStaging` to version `0.4.10` build `12`.

## [0.4.9] - 2026-06-13

### Fixed

- Stabilized WHOOP connection and display behavior:
  - WHOOP now remains connected when the access token expires but a refresh token is present.
  - WHOOP API 401 responses now try one access-token refresh before disconnecting.
  - Settings and Dashboard now use merged WHOOP sleep plus recovery summaries so Recovery, HRV, resting HR, SpO2, and skin temperature are available consistently.
  - Updated tracked WHOOP redirect setup docs/templates to `dosetap://whoop/callback`.

### Changed

- Bumped `DoseTap` and `DoseTapStaging` to version `0.4.9` build `11`.

## [0.4.8] - 2026-06-13

### Fixed

- Prevented debug startup breakpoints when persisted active dose state is already invalid:
  - `SessionRepository` now quarantines any active dose invariant violation on reload, not only a short allowlist.
  - Invariant failures still log through `os.Logger` and diagnostics, but app startup no longer stops on `SessionRepository.shared`.
  - Added regression coverage for legacy noncanonical active dose events.

### Changed

- Bumped `DoseTap` and `DoseTapStaging` to version `0.4.8` build `10`.

## [0.4.7] - 2026-06-13

### Fixed

- Closed the CloudKit delete tombstone split-brain window:
  - CloudKit-tracked sleep, dose, morning check-in, pre-sleep, medication, and session deletes now fail closed if outbound tombstone queueing fails.
  - Local delete rows and outbound tombstones now commit in the same SQLite transaction for these delete paths.
  - Morning check-in delete now clears derived morning symptom events in the same transaction as the source row and normalized submission delete.
  - Added rollback tests proving local rows remain when the tombstone queue is unavailable.

### Changed

- Bumped `DoseTap` and `DoseTapStaging` to version `0.4.7` build `9`.

## [0.4.6] - 2026-06-13

### Fixed

- Closed the pre-sleep and morning check-in symptom split-brain window:
  - Source row save, normalized `checkin_submissions` upsert, and derived symptom event replacement now run in one SQLite transaction.
  - Pre-sleep sync upsert and pre-sleep delete now use the same transaction boundary for source, normalized submission, and derived symptom cleanup.
  - Added rollback tests for new pre-sleep saves, pre-sleep edits, and morning saves when derived symptom replacement fails.

### Changed

- Bumped `DoseTap` and `DoseTapStaging` to version `0.4.6` build `8`.

## [0.4.5] - 2026-06-13

### Fixed

- Added edit-safe source identity for derived symptom events:
  - Added `source_record_id` and `source_entry_key` to `symptom_events` and `symptom_command_log`.
  - Added a replace-by-source storage API so edits to the same pre-sleep or morning row replace prior derived symptom rows instead of appending stale rows.
  - Wired pre-sleep pain entries and morning physical pain entries into the normalized symptom event log.
  - Clearing or deleting a source row now clears its derived symptom rows and rebuilds or removes session symptom summaries.

### Changed

- Bumped SQLite `user_version` to `3`.
- Bumped `DoseTap` and `DoseTapStaging` to version `0.4.5` build `7`.

## [0.4.4] - 2026-06-13

### Added

- Added the native symptom-event storage foundation for future Body Map Symptom Check-in:
  - SQLite tables for `symptom_events`, `symptom_locations`, `body_map_points`, `symptom_command_log`, and `symptom_summaries`.
  - Typed symptom event, location, point, and summary models with severity and normalized-point validation.
  - A single idempotent symptom-event write gate through `EventStorage` and `SessionRepository`.
  - Session discovery, session deletion, and legacy session-id migration coverage for symptom events.
  - Focused storage tests for schema idempotency, persistence, summaries, idempotency, and cascading deletes.

### Changed

- Bumped SQLite `user_version` to `2`.
- Bumped `DoseTap` and `DoseTapStaging` to version `0.4.4` build `6`.

## [0.4.3] - 2026-06-12

### Fixed

- **P0 Tonight home state resolver**
  - Added a single resolved home presentation state for Tonight so the screen chooses the primary workflow before rendering secondary sections.
  - Stopped the screenshot state from showing a separate "Ready for Dose 1 / Tap below to start" status card alongside the actual Dose 1 button.
  - Gated "Wake Up & End Session" to the closeout workflow instead of showing it as a peer action while Dose 1 is ready.
  - Kept previous incomplete check-ins non-blocking unless they affect the current session identity, rollover, or dose state.
  - Removed the Settings tab's separate runtime color-scheme override so all main tabs follow the app shell theme.
  - Extended the tab split-brain CI guard to reject direct tab-level `settings.colorScheme` ownership.
  - Updated compact Timeline, History, Dashboard, and Settings tab roots from `NavigationView` to `NavigationStack` for consistent iOS 16 navigation behavior.
  - Made pre-sleep and morning check-in carry-forward default on for new entries.
  - Changed pre-sleep "Use last" to copy the latest completed pre-sleep check, carry time-of-day fields onto the new night, and drop one-off freeform notes.
  - Made new morning check-ins fall back to the latest prior morning check-in when no explicit saved template exists, while avoiding stale dose-reconciliation reasons.

### Changed

- Bumped `DoseTap` and `DoseTapStaging` to version `0.4.3` build `5`.

## [0.4.2] - 2026-06-12

### Fixed

- **P0 dose sequence persistence**
  - Blocked Dose 2 persistence unless an active canonical Dose 1 exists.
  - Recovered persisted Dose 2 without Dose 1 by quarantining the active session with `invalid_dose_state` instead of crashing on launch.
  - Made Dose 1 undo clear dependent Dose 2, extra dose, skip, snooze, and alarm state.

- **P0 snooze split-brain prevention**
  - Made snooze persistence fail closed unless an active Dose 1 session is still open.
  - Changed snooze coordination to commit repository state before alarm rescheduling and roll back repository state if alarm scheduling fails.
  - Added persisted snooze invariants so snooze-only active state is detected and recovered.

### Changed

- Bumped `DoseTap` and `DoseTapStaging` to version `0.4.2` build `4`.

## [0.4.1] - 2026-06-12

### Fixed

- **P0 dose action feedback**
  - Added shared dose action result presentation for success, blocked, and confirmation coordinator results.
  - Wired `CompactDoseButton` and `DoseButtonsSection` so blocked Dose 2, snooze, skip, and override results are no longer silently ignored.
  - Added focused app tests for dose action result presentation.

- **CloudKit readiness validation**
  - Fixed the zsh readiness gate by avoiding the reserved `status` variable name.
  - Made release preflight print app-version checker progress and use the longer build-settings timeout needed by Xcode.
  - Raised the default build-settings watchdog to 240 seconds after local Xcode reads exceeded 120 seconds.
  - Made tagged release preflight fail when `DOSETAP_CERT_PINS` is unset instead of reporting a warning-only pass.

- **Sleep event mapping**
  - Canonicalized Brief Wake aliases to `wake_temp` at the repository boundary and in the legacy storage migration.
  - Fixed the doc lint schema-version gate so missing schema versions no longer pass as blank matches.

- **Migration state hardening**
  - Added a SQLite `schema_migrations` ledger for one-time data migrations while preserving existing UserDefaults flags for current installs.
  - Bumped SQLite `user_version` to `1` and added a regression test that storage initialization applies it.
  - Replaced duplicate-column-error based additive migrations with explicit column-exists checks.

### Changed

- **Dose command composition**
  - Moved dose core, coordinator, undo, URL router, Flic, and notification snooze wiring into `AppContainer`.
  - Bumped `DoseTap` and `DoseTapStaging` to version `0.4.1` build `3`.

## [0.4.0] - 2026-06-12

### Added

- **Build identity enforcement**
  - Set `DoseTap` and `DoseTapStaging` app targets to version `0.4.0` build `2`.
  - Added `tools/check_app_version.sh` to validate app/staging Debug and Release version/build consistency.
  - Wired app version/build validation into release preflight, CI, PR checklist, and the Linear workflow handoff standard.

- **Planner turnover control for Tonight UI**
  - Added `After check-in, show upcoming night` setting in Night Schedule.
  - Added `plannerSessionKey(for:)` path to keep planner-facing screens consistent after morning check-in.
  - Added regression tests for planner key behavior with toggle on/off.

- **Weekly workday sleep setup flow**
  - Added quick "workday/off-day" weekly schedule template controls.
  - Added setup-wizard entry point to configure weekly workday patterns.

- **Forensic Improvements to Diagnostic Logging (v2.15.0)** - Aviation-grade forensic hardening
  - Per-session `seq` counter for event ordering under timestamp collision
  - `constants_hash` on terminal events (`session.completed`, `timezone.changed`) for drift detection
  - `invariant.violation` event type for "should never happen" conditions
  - `logInvariantViolation(name:reason:sessionId:)` convenience method
  - Session trace reading guide: `docs/HOW_TO_READ_A_SESSION_TRACE.md`
  - Documented `session_id` semantic freeze (grouping key, not unique identifier)
  - Documented `errors.jsonl` as lens for triage, not evidence

- **Diagnostic Logging System (v2.14.0)** - Session-scoped diagnostic logging for debugging and support
  - DiagnosticEvent enum mirroring SSOT state names exactly
  - DiagnosticLogger actor with JSONL file output
  - Session metadata (meta.json) with device/app context
  - **Tier 1 Critical Events:** App lifecycle, timezone changes, notification delivery, undo flow
  - **Tier 2 Session Context Events:** Sleep event logging, pre-sleep log, morning check-in
  - Phase transition logging at edges only (window.opened, nearClose, expired)
  - SessionTraceExporter in Settings → Export Session Diagnostics
  - Local export only, no cloud upload, no health data
  - 14-day retention with automatic pruning
  - Documentation: `docs/DIAGNOSTIC_LOGGING.md`
  - Implementation: `ios/Core/DiagnosticEvent.swift`, `ios/Core/DiagnosticLogger.swift`
  - SSOT contract: Every log MUST have session_id, views MAY NOT call logger

- **Night Mode theme** - Circadian-friendly red light mode eliminating all blue wavelengths for nighttime medication checks
  - Three theme options: Light, Dark, Night Mode (red light)
  - Global red color filter (`.colorMultiply()`) removes blue light exposure
  - Persistent theme selection via UserDefaults
  - Theme picker in Settings → Appearance section
  - Medical benefit: Protects melatonin production during 2-4 AM dose checks
  - Documentation: `docs/NIGHT_MODE.md`
  - Implementation: `ios/DoseTap/Theme/AppTheme.swift`, `ios/DoseTap/Views/ThemeSettingsView.swift`

- HealthKitProviding protocol for test isolation (GAP A)
- TimeCorrectnessTests: 14 tests for 6 PM boundary, DST, timezone edge cases (GAP B)
- ExportIntegrityTests: 6 tests for row counts and secrets redaction (GAP C)
- SSOT regression guards preventing stored dose state (GAP D)
- Dynamic test count references in documentation (GAP E)

### Changed

- **Audit branch stabilization and refactor pass**
  - Split oversized dashboard, setup, pre-sleep, history, timeline, night-review, and morning-check-in files into coherent modules.
  - Split `SessionRepository` and `EventStorage` extensions by concern, and quarantined deferred CloudKit plus legacy Core Data compatibility paths under explicit legacy naming.
  - Clarified build-product boundaries with `DoseTap.Local.entitlements`, `DoseTap.Cloud.entitlements`, and staging-only CloudKit validation guidance.
  - Added App Store submission artifacts including privacy manifest, support/privacy surfaces, and release-preflight hardening.

- **Theme-stable schedule time pickers**
  - Replaced compact schedule DatePickers with sheet-based wheel pickers in Settings, Setup Wizard, and Weekly Schedule.
  - Prevents light/dark/night-specific rendering differences for sleep schedule controls.

- **Tonight surface consistency**
  - Aligned remaining planner-facing views (timeline, quick log, night review, pre-sleep nap summary) to planner key behavior after check-in.

- Repository cleanup: Archived dated audit reports to `docs/archive/`
- Archived WHOOP OAuth test scripts to `archive/tools_whoop/`
- Moved historical audit files to `archive/audits_2026-01/`
- Deleted build artifacts and test logs from root directory
- Moved unused ContentView variants to `ios/DoseTap/legacy/`

- Removed hardcoded test counts from docs (architecture.md, README.md, FEATURE_ROADMAP.md)
- Archived historical code review docs to `archive/audits_2025-12-24/`

### Fixed
- **Release validation reachability** - `ci.yml` now runs on `v*` tag pushes so the existing release-pinning validation job can execute for tagged builds.
- **Bounded Xcode build-setting reads** - `check_app_version.sh` and `check_cloudkit_readiness.sh` use watchdogs around `xcodebuild -showBuildSettings` so automation fails cleanly instead of hanging.

- **Local-vs-staging product boundary drift**
  - Removed dead setup-wizard cloud-sync preference.
  - Hid the manual CloudKit sync action in the local-first shipping target.
  - Updated live docs/runbooks so CloudKit validation points at `DoseTapStaging`, not the shipping app target.

- **P1: Notification ID mismatch** — Unified `SessionRepository.sessionNotificationIdentifiers` with `AlarmService.NotificationID` (`dosetap_*` prefix). Previously 6 cancel call sites used IDs that had zero overlap with what AlarmService actually schedules, leaving orphan notifications.
- **P1: Flic alarm parity** — `FlicButtonService` dose 1 path now schedules wake alarm + dose 2 reminders; dose 2 / skip paths now cancel all alarms. Previously Flic dose actions had no alarm side effects.
- **P2: Critical alerts capability gating** — Added `canUseCriticalAlerts` guard in `AlarmService` that checks both `UserSettingsManager.criticalAlertsEnabled` and an Info.plist `CriticalAlertsCapabilityEnabled` flag. Notifications gracefully fall back to `.timeSensitive` when the Apple entitlement is not yet approved. Entitlement key is added to `.entitlements` files only after Apple approval.
- **P2: Notification permission recovery** — `SettingsView` now detects iOS `.denied` authorization when user enables notifications, resets the toggle, and offers a button to open iOS Settings. Previously permission denial was a one-shot dead end.
- **P2: Channel parity for dose actions** — URLRouter, History `DoseButtonsSection`, and CompactDoseButton now all cancel alarms on dose 2 / skip / late override. Post-skip dose 2 override enabled across all surfaces (was UI-only).
- **P2: Extra dose via deep link** — URLRouter `dose2` path now supports extra dose (dose 3+) when dose 2 is already taken.
- **P3: Alarm sound fallback** — Removed dead `alarm_tone.caf` lookup; alarm sound now uses system sound fallback directly.
- Foreign key enforcement in SQLite (`PRAGMA foreign_keys = ON`)
- HealthKitService syntax error preventing compilation
- Missing source file references in Xcode project

## [0.1.0] - 2025-12-24

### Added
- Initial DoseCore SwiftPM package with dose window calculations
- SessionRepository for managing dose sessions
- EventStorage with SQLite backend
- 262 SwiftPM tests (DoseCoreTests)
- 32 Xcode tests (DoseTapTests)
- SSOT documentation in `docs/SSOT/`
- CI workflow with SwiftPM and Xcode test jobs
