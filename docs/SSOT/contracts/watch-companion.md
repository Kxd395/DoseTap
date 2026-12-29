# Watch Companion Contract (`DoseTapWatch`)

Status: Current authority (device candidate; physical and simulator-runtime acceptance open under DOSETAP-115)
Last verified: 2026-12-24
Scope: `DoseTapWatch` (`com.dosetap.ios.watchkitapp`), paired with `DoseTap` (`com.dosetap.ios`)

## Architecture and No Split-Brain Invariant

`DoseTapWatch` is a presentation and command client focused on nighttime dosing and bathroom events. It does not own an independent medication state machine, SQLite store, alarm scheduler, or session lifecycle.

- **Single source of truth:** All durable medication and sleep-event writes commit on the paired iPhone through `DoseActionCoordinator` and `SessionRepository` into SQLite before the watch displays success.
- **Canonical read model:** The iPhone projects committed state into a versioned `WatchSessionSnapshot` (schema version `1`, monotonic `snapshotRevision` per `publisherId`).
- **Live display ticks only:** Between snapshots, the watch runs `DoseCore.DoseWindowCalculator` solely to render phase and countdown ticks from absolute timestamps. Passing a timing boundary on the watch never writes, queues, or assumes a medication outcome.
- **Complications and widgets:** Deferred and proposal-only. No Watch App Group, WidgetKit extension, HealthKit access, or CloudKit access is enabled in version 1.

## Command Vocabulary and Transport

Wire envelopes use plist dictionaries with keys `dt.schema` (`Int`, version `1`), `dt.type` (`snapshot`, `command`, `ack`, `ackBatch`), `dt.payload` (`Data` UTF-8 JSON with sorted keys and seconds-since-1970 dates), and optional `dt.snapshot` on command replies.

| Command (`WatchCommandKind`) | Transport | Scope and safety boundary |
| --- | --- | --- |
| `logSleepEvent` (`bathroom`, `water`, `wake_temp`, `lights_out`) | `transferUserInfo` (persisted local queue) + live `sendMessage` when reachable | Captures original watch `occurredAt` timestamp. Offline queuing allowed. `wake_final` is excluded from the watch. |
| `undoSleepEvent` | `transferUserInfo` + live `sendMessage` when reachable; cancels matching pending transfer | Allowed within 5 s on watch UI and 600 s on iPhone; handles out-of-order arrival via tombstone receipt. |
| `confirmDose1` | Live `sendMessage` only (max age 120 s) | Two-step confirmation on watch; "now" only; valid intervals `[165, 180, 195, 210, 225]` or `noAlarm`; tonight-only (`remember: false`). Never queued offline. |
| `confirmDose2` | Live `sendMessage` only (max age 120 s) | Two-step confirmation on watch; "now" and in-window only (150:00–240:00 inclusive); optional `Dose2WakeKind`; overrides are never sent from watch. Never queued offline. |
| `snooze` | Live `sendMessage` only (max age 60 s) | Enabled only in `active` phase when `snoozeCount < maxSnoozes` and reminders are enabled; disabled in `nearClose` (`<= 15 min` remaining). Never queued offline. |
| `skipDose2` | Live `sendMessage` only (max age 120 s) | Two-step confirmation (`userConfirmed == true`); allowed in `active`, `nearClose`, and `closed`; blocked in `beforeWindow`. Never queued offline. |
| `requestSnapshot` | Live `sendMessage` only | Refreshes canonical snapshot without mutating state. |

## Review and delivery safeguards (DOSETAP-115, DOSETAP-133)

- Publish on relevant setting changes, session and alarm updates, appearance changes and lifecycle events. Publisher metadata and unrelated defaults writes cannot trigger another publication. Skip unsolicited snapshots without an installed, paired companion.
- Capture the publisher, treatment date, session, Dose 1, outcome and snooze state on opening a single-use Dose 1, Dose 2 or Skip review. Cancel on inactivity, disconnection, a material change or loss of eligibility. Recheck at confirmation and send the original expectation with a fresh issue time. Clock, event and revision updates alone do not renew consent. A stale response requires a new review.
- Schema 1 adds an optional publisher ID to expectations. The phone does not execute medication from an older Watch missing that binding or from a previous publisher. Return a matching final receipt if available, otherwise direct the user to check the phone. Snapshot and sleep-event transport remain compatible.
- Reply once to live requests, including a correlated retry response if the bridge is unavailable. On uncertain delivery, foreground and reconnect may request snapshots only for medication reconciliation. Only a final receipt matching both command ID and kind can resolve the outcome. An interrupted review still requires checking iPhone. Never infer success from a changed dose or replay medication. Only pending sleep events and their Undo commands may retry.

## Idempotency and Receipt Ledger (`watch_command_receipts`)

The iPhone persists an additive SQLite ledger table `watch_command_receipts` keyed by `command_id` (UUID):

1. Incoming decoded commands check the receipt ledger **before** age or policy checks. A previously finalized `command_id` returns its stored `WatchCommandAck` with `isReplay = true` without mutating medication or sleep rows again.
2. Before dispatching a new command, the router records an `in_flight` row; after completion, it updates the row to `final` with serialized `ack_json`, `result_event_id`, and `result_session_id`.
3. `retryLater` outcomes (such as storage unavailable before first unlock) are **not** finalized in the ledger so redelivery can proceed once storage becomes available.
4. On bridge startup, interrupted `in_flight` sleep-event rows finalize as `committed` if `sleep_events.id == command_id` already exists (otherwise the row is removed for redelivery); interrupted `in_flight` medication rows finalize as `stale(.interruptedReviewOnPhone)`.
5. Sleep events use `command_id` as `sleep_events.id` and check row existence before writing so duplicate delivery never overwrites a later user edit. Watch attribution is derived from joining `watch_command_receipts` without altering `sleep_events` columns.
6. Retention prunes finalized receipts older than 14 days and caps finalized history at the newest 1000 rows while preserving `in_flight` rows younger than 1 hour.

### Sleep-event Undo on iPhone (DOSETAP-133 / DOSETAP-115)

- The iPhone stores the Undo receipt and either the exact event deletion with its sync tombstone or a verified cancellation of an undelivered log in one SQLite transaction. Check pending targets for an already persisted event. A terminal failure, another command kind or an independently edited event cannot authorize a deletion.
- Check the final acknowledgment and target state before commit. Storage errors, incomplete reads, conflicting receipts and failed commits return `retryLater` without caching success. Duplicate delivery replays the same decision for that command and target. Publish deletion diagnostics and session changes only after a committed removal. An interrupted pending log must stay retryable if recovery cannot read the event.

## Late and Offline Sleep-Event Session Boundary Policy

`WatchSleepEventSessionPolicy` evaluates each `logSleepEvent` against the iPhone's current timezone and 18:00 rollover key (`sessionKey`):

1. `occurredAt > now + 300 s` -> reject `futureTimestamp`.
2. `now - occurredAt > 7 days` -> reject `tooOld`.
3. Open active session `A` and `expectedSessionId == A.id` -> attach to active session `A`.
4. Open active session `A`, `expectedSessionId == nil`, and `key(occurredAt) == A.sessionDate` -> attach to active session `A`.
5. `expectedSessionId == X` (`X != A.id`), `X` exists and is closed, and `occurredAt` falls within `[X.start - 1 h, X.end + 5 min]` -> attach to closed session `X`.
6. `expectedSessionId == X` exists but `occurredAt` is outside bounds -> reject `outsideSessionBounds`.
7. `expectedSessionId == X` does not exist (deleted) -> reject `sessionNotFound`.
8. No open session, `expectedSessionId == nil`, and `key(occurredAt) == key(now) == currentSessionKey` -> create current session and commit atomically.
9. All other cases -> reject `noMatchingSession`.

Rejected watch sleep events remain visible in the watch Night Log with explicit guidance to add them in iPhone History until dismissed by the user.

## Offline, Locked, Stale, and Denial Behavior

| Condition | Medication commands (`confirmDose1`, `confirmDose2`, `snooze`, `skipDose2`) | Sleep events (`bathroom`, `water`, `wake_temp`, `lights_out`) |
| --- | --- | --- |
| Reachable, iPhone unlocked | Routed serially through `DoseActionCoordinator` (`surface: .watch`); committed or mapped to `needsPhone` / `blocked` / `stale`. | Committed immediately with `occurredAt`; watch updates pill from Queued to Saved. |
| Reachable, iPhone locked after first unlock | Controlled by `WatchCompanionSchema.medicationCommandsWhilePhoneLocked` (default `true`; owner gate G11). When `false`, returns `blocked(.phoneLocked)`. | Allowed and committed (SQLite readable/writable after first unlock). |
| Storage unavailable (before first unlock or DB open error) | Returns `retryLater(.phoneStorageUnavailable)`; no receipt stored; nothing recorded. | Returns `retryLater(.phoneStorageUnavailable)`; watch retains queued item; phone retries on protected-data-available. |
| Phone unreachable or app not installed | Disabled on watch; never queued. Validator rejects `.queued` transport with `liveTransportRequired`. | Persisted locally on watch and sent via `transferUserInfo`; reconciled when phone becomes reachable. |
| Stale expectation (session, dose1, dose2, skip, or snooze count changed) | Returns `stale(...)` plus fresh snapshot; nothing recorded. | Handled by the 9-row session-boundary policy above. |
| Complex policy escalation (early Dose 2, work/wake warning, expired window, extra dose, unknown Dose 1 time, active phone review) | Returns `needsPhone(...)`; nothing recorded on watch; user reviews on iPhone. | Cooldown enforced on watch UI only. |

## Nighttime Ergonomics and Accessibility

- True black OLED background (`#000000`) with warm red/amber tokens aligned to `AppTheme.night` (no blue or green wavelengths).
- Spatial separation between the one-tap Bathroom tile and the two-step Dose control section; no layout shift on status change.
- Confirmation buttons arm after 0.75 s (bypassed when VoiceOver is running) to prevent accidental carry-over taps.
- No `digitalCrownRotation` or double-tap hand gesture shortcuts on medication or Bathroom controls.
- Full VoiceOver labels/values/hints, Dynamic Type scaling (`ViewThatFits`), Reduce Motion support, and minute-granularity Always-On (`isLuminanceReduced`) presentation.
