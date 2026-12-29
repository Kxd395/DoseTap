# DoseTap

DoseTap is a local-first iOS app that helps patients manage two-dose nighttime medication timing and track sleep-related events.

For a presentation-ready description of the nightly workflow, Apple Health integration and planned WHOOP feature, see the [product overview](docs/PRODUCT_OVERVIEW.md).

For local work, use `/Volumes/Developer/projects/DoseTap-main`. The [working-folder guide](docs/WORKSPACE_GUIDE.md) explains the preserved checkout, archives and pending branches. The [September 30 dashboard roadmap](docs/plans/dashboard-2026-09-30/README.md) organizes the four proposed feature documents.

## Core Behavior

- Dose 1 starts the session. Dose 2 uses the configured timing window. Early recording retains its explicit confirmation; after the window closes, users can record an occurrence already taken or explicitly mark it missed.
- Late Dose 2 stays Dose 2 (with a late flag). Extra dose starts at dose index 3+ only.
- Sessions are closed by morning check-in completion, not midnight. Fallbacks: prep-time soft rollover and missed check-in cutoff.
- Sleep events (bathroom, lights out, brief wake, etc.) are logged and attached to the active session.
- Nap tracking exists as "Nap Start" and "Nap End" events, paired in History.

## Data Retention

- Clinical records are stored locally in SQLite. Preferences, diagnostic files and Keychain credentials have separate owners; Apple Health and WHOOP records remain provider-owned.
- Deleting the app removes its sandbox; it does not delete external provider records or establish that Keychain credentials were removed.
- Settings offers reporting exports, including CSV. These are not a complete app backup; see the [collection and export inventory](docs/audit/2026-09-12/README.md).
- Shipping builds are local-first. CloudKit sync is limited to the `DoseTapStaging` validation target and is not active in the shipping `DoseTap` target.

## HealthKit

- With permission, DoseTap reads sleep analysis, heart rate, respiratory rate, heart rate variability (SDNN), resting heart rate, blood oxygen, sleeping wrist temperature and breathing disturbances when available. It requests no write access.
- Preference is stored in `UserSettingsManager.healthKitEnabled`.
- Authorization is checked via `HealthKitService.isAuthorized` and may need re-grant after reinstall.
- Sleep onset, estimated sleep ending and total sleep come from the available Apple Health sleep intervals in the selected main episode. Tapping Wake Up and completing the morning check-in record separate app actions; they do not extend the measured sleep total. See [which time means what](docs/PRODUCT_OVERVIEW.md#which-time-means-what).

## Planned WHOOP feature

A near-term DoseTap feature is planned to bring WHOOP sleep and recovery context alongside dose records and morning observations. Integration code exists; production enablement and live validation remain open, with no committed release date. Apple Health and WHOOP remain separate named sources. See the [product roadmap explanation](docs/PRODUCT_OVERVIEW.md#whoop-planned-near-term-dosetap-feature) and [integration gates](docs/WHOOP_INTEGRATION.md).

## Quick Start

Agent-assisted SwiftUI work uses the repo-local [SwiftUI Pro skill](.agents/skills/swiftui-pro/SKILL.md). Start with `$swiftui-pro` followed by the task, for example: `$swiftui-pro Review the daytime check-in for accessibility and unnecessary steps.` See its [DoseTap integration notes](.agents/skills/swiftui-pro/UPSTREAM.md) for compatibility and update guidance.

```bash
# Build core logic + run tests
swift build
swift test

# Open iOS app in Xcode
open ios/DoseTap.xcodeproj
```

### Local development without signing

For day-to-day work you don't need a valid signing cert:

- Run on **iPhone Simulator** with the **Debug** build configuration
  (Product → Scheme → Edit Scheme → Run → Info → Build Configuration: Debug)
- Command line:

  ```bash
  xcodebuild build \
    -project ios/DoseTap.xcodeproj -scheme DoseTap \
    -destination 'generic/platform=iOS Simulator' \
    CODE_SIGNING_ALLOWED=NO
  ```

Signing is only required for physical devices, archive builds, and TestFlight.
If Xcode shows "Unable to process request - PLA Update available", sign in at
<https://developer.apple.com/account> and accept the latest Program License Agreement.

## Separate iPad reporting app

The read-only DoseTap Dashboard candidate is generated from `ipad/project.yml`.
See [nearby reporting setup and acceptance](docs/review/2026-09-26-nearby-ipad-dashboard.md).
It uses explicit foreground pairing; cloud and background synchronization are not enabled.

## Documentation

- Documentation lifecycle and authority: `docs/README.md`
- Current behavior SSOT: `docs/SSOT/README.md`
- Current work and Plane ownership: `docs/PLANNING.md`
- Agent workflow and verified Plane closeout: `AGENTS.md`, `.agents/plane-workflow.yml`, and `WORKFLOW.md`
- Architecture: `docs/architecture/README.md`
- Testing and release evidence: `docs/TESTING_GUIDE.md` and `docs/PRODUCTION_READINESS_CHECKLIST.md`
- Historical evidence and superseded plans: `docs/archive/`

## License

Proprietary.
