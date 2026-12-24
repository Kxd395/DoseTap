# Companion Target Status

Status: Current companion-target authority
Last verified: 2026-12-24
Authority: `docs/SSOT/contracts/companion-targets.json`

## Current product status

DoseTap ships the iPhone app. A watchOS companion (`DoseTapWatch`, bundle identifier `com.dosetap.ios.watchkitapp`, embedded in `DoseTap`) is a **device candidate with acceptance open** tracked under DOSETAP-115. It is built and verified for embedding in CI, but is not supported or released until all acceptance gates in `docs/SSOT/contracts/companion-targets.json` close.

Widgets (Home Screen, Lock Screen) and watchOS complications/Smart Stack extensions remain **proposal-only** and deferred.

Historical design-reference sources remain archived outside the shipping target trees under:

- `proposals/companions/watchos/DoseTapWatch`
- `proposals/companions/widget`

Proposal sources are retained for reference only. They are never compiled, packaged, installed, or linked into the shipping Xcode project.

## CI contract

`tools/check_companion_targets.sh` reads `docs/SSOT/contracts/companion-targets.json` (schema version 2) and enforces all of the following:

- `support_status` is explicitly declared (`watch_candidate_acceptance_open` for the promoted `DoseTapWatch` candidate);
- only `DoseTapWatch` is listed in `supported_targets`, with bundle ID `com.dosetap.ios.watchkitapp`, companion `com.dosetap.ios`, zero entitlements, no App Group, and `complications: "deferred"`;
- `watchos/DoseTapWatch/DoseTapWatchApp.swift`, the shared `DoseTapWatch` scheme, and `.github/workflows/ci-watch.yml` (with watchOS Simulator build and `tools/check_watch_embedding.sh`) are present;
- no widget source exists under `ios/DoseTap/Widget`, no proposal symbols (`DoseTapWidgets`, `SharedDoseState`, `WatchComplications`, `WatchDoseViewModel`) or extension product types are referenced in `ios/DoseTap.xcodeproj`, and `WidgetKit` is absent from shipping targets;
- the Xcode embedding graph embeds `DoseTapWatch.app` in `DoseTap` (`$(CONTENTS_FOLDER_PATH)/Watch`) and does not embed it in `DoseTapStaging`;
- `WatchConnectivity` / `WCSession` usage in the iPhone tree is confined to `ios/DoseTap/Watch/`;
- `watchos/` never references iPhone persistence or dose mutation APIs (`SessionRepository`, `EventStorage`, `setDose1Time`, `setDose2Time`, `saveDose`, `skipDose2`), and `transferUserInfo` is confined to `watchos/DoseTapWatch/Connectivity/WatchCommandSender.swift`.

## Promotion requirements (`DoseTapWatch`)

1. Dedicated watchOS Xcode application target (`DoseTapWatch`) and shared scheme (`DoseTapWatch.xcscheme`) embedded in `DoseTap`: active under DOSETAP-115.
2. Explicit bundle identifier (`com.dosetap.ios.watchkitapp`), companion bundle ID (`com.dosetap.ios`), no App Group or entitlements in v1, deployment target `watchOS 10.0`, `PrivacyInfo.xcprivacy`, and version parity guard: active under DOSETAP-115.
3. One canonical read model (`WatchSessionSnapshot`) projected strictly from committed iPhone state: active under DOSETAP-115.
4. No independent watch medication state machine: active under DOSETAP-115.
5. All medication actions routed through the iPhone's `DoseActionCoordinator` (`surface: .watch`) with explicit confirmation, live-only transport, idempotency ledger (`watch_command_receipts`), and offline bathroom session-boundary policy: active under DOSETAP-115.
6. Automated SwiftPM (`DoseCoreTests`) and XCTest (`DoseTapTests`) characterization coverage for 150-minute/240-minute inclusive boundaries, skip/snooze, stale state, timezone changes, restart, offline bathroom replay, idempotency, and unavailable-phone behavior: active under DOSETAP-115.
7. CI workflow (`.github/workflows/ci-watch.yml`) building `DoseTapWatch` for `generic/platform=watchOS Simulator` and verifying bundle embedding via `tools/check_watch_embedding.sh`: active under DOSETAP-115.
8. Owner-observed installation, state parity, offline bathroom replay, locked-phone behavior, dark-room readability, accessibility, haptics, and privacy/release acceptance on real Apple Watch and iPhone hardware: **open**.

Until gate 8 closes, release notes and planning docs must describe `DoseTapWatch` as a device candidate with acceptance open — never “shipped” or “released.” Widgets and watch complications remain “proposal-only” or “deferred.”

## Rollback

Remove the `DoseTapWatch` target, Embed Watch Content build phase, `DoseTapWatch.xcscheme`, `watchos/DoseTapWatch/`, `ios/DoseTap/Watch/`, `ios/DoseTap/DoseActionCoordinator+Watch.swift`, `ios/DoseTap/Storage/SessionRepositoryWatch.swift`, `ios/DoseTap/Storage/EventStorage+WatchCommands.swift`, `.github/workflows/ci-watch.yml`, and revert `docs/SSOT/contracts/companion-targets.json` to schema version 1 (`proposal_only`). The additive `watch_command_receipts` table does not modify existing tables and may remain safely.
