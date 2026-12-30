# DoseTap SSOT (Single Source of Truth)

Status: Current behavior authority
Last verified: 2026-12-30
SSOT revision: 0.5.5
App version defined in this revision's Xcode project: 0.5.5 (126)

The iPhone TestFlight candidate uses the version and build above. The development app keeps the paired Watch path and its existing diary backup settings. The separately packaged Store app uses the same bundle ID. Installing one over the other changes the active build and recovery policy.

[Weekly work context](navigation.md) (DOSETAP-135) is optional. In Settings > Weekly Schedule, select shift start days, optional hours and the check-in preference. Morning Check-In uses the saved wake date and can highlight transitions into and out of work blocks. An edit there applies to one entry. [Planned hours](contracts/work-block-context.md) stay separate from attendance, reported work and dose evidence.

Integration and acceptance evidence: [Quick-log availability](../review/2026-09-24-quick-log-availability.md), [Excel contrast delivery](../review/2026-09-22-excel-contrast-delivery.md), [export delivery record](../review/2026-09-17-export-failure-diagnosis.md) and the DOSETAP-72 and DOSETAP-13 Plane workpads. The project version alone does not establish acceptance.

This document is the authoritative specification for current DoseTap behavior. It describes the intended shipping contract and is checked against the implementation. A code/spec mismatch is a defect to reconcile explicitly; changing this file must not be used to hide an unsafe implementation change.

## iPhone review scope and recovery

Read earlier setup flags before the first diary open. A previous setup with a newly created diary shows recovery options. A successful rollback of an interrupted restore preserves the original diary and must never trigger the missing-diary notice. Explicitly incomplete setup remains incomplete. Pre-backup cleanup, cold launch and full reset remove orphaned temporary SQLite snapshots and their WAL, SHM and journal files only for DoseTap's exact UUID-based staging names. Links, unrelated files and the live diary are outside this sweep.

The setup wizard applies permission choices before publishing completion. Ordinary notification permissions and iOS 26 system alarm authorization are separate. Sleep schedule validation uses local wall-clock minutes, including intervals that cross midnight. The Apple Health sleep summary is descriptive and does not recommend reminder changes.

Use the [iPhone archive procedure](../../tools/iphone_release.md) for phone-only distribution. It omits the Watch transport, Nearby iPad publishing and discovery, DoseTap server clients, CloudKit, Health-derived Weekly Planner and scheduled ZIP processing. Manual reports and encrypted backup remain available. Normal network-enabled Release builds continue to require validated pins.

The Store edition requests exclusion of the live diary and associated SQLite files from system device backup on each open and replacement. Saved health preferences and temporary recovery files also request exclusion. Settings > Manage History explains how to save an encrypted diary file off the phone. Restoring on a replacement phone needs the file and passphrase. Dismissing the share sheet does not establish that a durable backup exists. iOS controls actual backup behavior. The developer edition keeps the existing diary backup policy.

Medication selection starts empty. Record only confirmed amounts. Stock, prescriptions and preparation amounts do not replace a dose log. An automatic call-by estimate requires a currently effective confirmed plan and known usable stock. An unavailable estimate cannot schedule a placeholder reminder. A separately chosen calendar reminder remains available.

If DoseTap cannot read dose history, it clears the estimate, preserves any pending automatic reminder and follow-up, and asks the user to retry. Manual reminders can still use their chosen date. An earlier-date suggestion requires a successful history read.

## No alarm reminder choice

Turning off Enable Dose Notifications removes the app's Dose 2 notification requests and verifies their removal. An authorized AlarmKit wake is independent. The switch does not turn off AlarmKit or supply reminders.

Dose 1 reminder choice: the existing interval pills are followed by **No alarm**.
This is an explicit tonight-only opt-out from the active session's Dose 2 wake,
snooze/follow-up and window reminders. Selecting it alone records nothing; dose
confirmation saves medication first, then verifies cancellation. Failed writes
retain the choice and leave preferences/reminders untouched. Cancellation failure
keeps the dose and exposes retry. A separately saved usual choice may be No alarm;
global notifications and medication timing windows do not change. Restart and
History correction must not automatically recreate opted-out reminders. Explicit
alarm changes may re-enable them for the still-active dose.

## Questionnaire accessibility and completion (DOSETAP-81)

Shared morning/bedtime choices expose selected state to assistive technology and
show a non-color selection indicator. Morning driving-confidence and daytime-
sleepiness sliders identify their question and current score without changing
their existing scales or self-report meaning. Bedtime page changes honor either
the app or system Reduce Motion preference while retaining the same answers.
Morning completion remains reachable below the scrolling form and above the
keyboard. One submission owner retains save failures, retry, reminder warnings
and explicit History confirmation; closing alone still does not save a draft.

## Tonight after a missed morning check-in (DOSETAP-90, DOSETAP-134)

The morning cutoff and the 6 PM treatment-date rollover are separate. Between
them the current date can still identify one closed night. Before showing a
morning action, check the session date and ID against exactly one closed sleep
session, the medication ledger and zero or one matching morning record in one
SQLite read. A missed cutoff or preparation rollover with no check-in offers
**Finish morning check-in**. A linked answer opens that answer for editing.
Ambiguous identities, invalid sessions and unreadable evidence cannot open
this route. Original dose actions, live timers and extra-dose logging stay
blocked. The read-only timing card uses the checked rows and their precision.

Save the late answers, normalized submission, symptom projections and both
closed-session statuses in one transaction. Preserve the original end times.
Recheck ownership before saving and reload after commit. A retry must not
repeat an independently committed correction. Rollover invalidates the old
form. History remains available for the original date. Upcoming pre-sleep
entries target the next local date only and never log lights out against the
closed night. Bottle tracking, the independent diary and weekly insights stay
available. The cleared live session remains closed until the date rolls over.

## Daytime check-in access (DOSETAP-58)

Tonight provides a Daytime check-in card under Other records, after the nightly
actions and quick log (DOSETAP-90). It is available
when a previous night needs review or morning closeout is complete, including
after normal morning check-in closes tonight's single verified session
(`checkin_completed`) and across reloads or relaunches until evening rollover.
Verified morning-closed nights keep duplicate Dose 1 and extra-dose actions
blocked while preserving verified closeout status, Daytime check-in, and
independent Log Medication with sheet presenters mounted outside the nightly
action barrier. Read failures remain strictly separated from verified closed
nights and ambiguous History evidence and are never ignored. Record now
opens the existing unanswered custom diary directly. A successful durable save
returns to Tonight with its recording timestamp; cancellation shows no success.
Review check-ins opens the independent ledger. Reminder setup is reachable from
both this card and the ledger, using the existing explicit Save reminder flow.
Opening these routes does not enable a reminder or record medication.

Daytime reminder opens with the saved scheduling status and last-check time.
After successful notification readback it shows the next future queued attempt
and the end of the verified queue. Permission denial links to iOS Settings.
Reconciliation clears stale queue evidence before checking; a saved routine alone
does not claim a notification is queued or delivered. Save is also in the toolbar.

Randomized wake routines optionally offer three workday windows (2–4, 6–9,
and 11–13 hours after reported wake) and two off-day windows (3–5 and 8–10).
Saved work status and separate bedtime cutoffs are required; times remain stable
on refresh and missing wake evidence never becomes a guessed schedule.

Sleep suppression also reads explicitly reported final wake from the validated
night-outcome history. Earlier lights-out cannot keep suppressing after that wake;
later sleep and unfinished naps remain suppressors. Future events do not describe
current sleep, and unreadable evidence cannot produce a verified reminder queue.
Batch snapshots keep SQL query counts independent of retained-night count while
rechecking sources after asynchronous notification work.

When sleep evidence pauses reminders, the screen lists every applicable saved
cause (open dose session, nap start, lights out) with its occurrence date/time
and the evidence capture time, displayed in the device timezone. These describe
saved records, not a claim that the person is currently asleep. A same-time end
does not count as a later end. Reasons come from the same snapshot and predicates
that decide suppression; no extra queries, inferred wake, or record edits occur.
Each refresh clears prior explanations before reading. Only successfully saved
sleep suppression with verified owned-request cancellation publishes reasons;
paused routines, denied permission, rejected actions and failures show no stale
sleep explanation. Multiple simultaneous causes remain visible.

## Physician review preparation (DOSETAP-59)

The [physician review contract](contracts/physician-review.md) defines completed-visit anchors, explicit report bounds, immutable preview snapshots and unscored notes. It does not authorize automatic sharing or instrument scoring.

## Canonical References

- Phone dashboard reporting supports 7/28/90 days, 6/12 calendar months, legacy 14/30-day and All Time choices, reviewed custom bounds and Since last completed visit. Custom and visit periods reuse the completed-visit ledger and `PhysicianReportPeriod`; a future booking cannot anchor a report. The captured timezone, cutoff and query bounds remain fixed during each refresh. Invalid bounds or a failed visit-ledger read produce no substituted period. Dashboard membership remains whole treatment nights with an 18:00 rollover; boundary nights can include observations outside the exact reviewed instants and are labeled accordingly. Custom/visit views have no inferred prior-period comparison. Provider retrieval limits and stale snapshots remain explicit.
- Independent daytime observations use `DashboardReportingRange.daytimeWindow`, which anchors preset bounds to Gregorian local civil days and keeps the captured instant as an exclusive upper cutoff. Custom and completed-visit periods retain their exact reviewed instants; daytime membership never uses the overnight 18:00 rollover. All Time begins at the earliest actual evidence timestamp supplied by the caller; absent evidence remains an unknown start with zero calendar-day coverage, never a synthetic epoch or a numeric sleepiness result. Empty windows produce no diary analysis.

- Recorded-measure questionnaire details display a saved pre-sleep session ID verbatim when present and “Not stored” when absent. This display does not infer a session association or change the saved record.

- Code entry points: `ios/DoseTap/Storage/SessionRepository.swift`, `ios/Core/DoseTapCore.swift`, `ios/DoseTap/ContentView.swift`
- Views: `ios/DoseTap/Views/TonightView.swift`, `ios/DoseTap/Views/CompactDoseButton.swift`, `ios/DoseTap/Views/DetailsView.swift`
- Storage: `ios/DoseTap/Storage/EventStorage.swift` and the maintained `ios/DoseTap/Storage/EventStorage+*.swift` extensions
- Executable schema: `ios/DoseTap/Storage/EventStorage+Schema.swift`
- Human-readable schema: `docs/DATABASE_SCHEMA.md`
- Dose persistence contract: `docs/SSOT/dose-state-persistence.md`
- Alarm scheduling contract: `docs/SSOT/alarm-scheduling.md`
- Local order reminder contract: `docs/SSOT/supply-reminder.md`
- Local bottle tracking, confirmed quantity and preparations: [Bottle tracking](bottle-tracking.md)
- Data dictionary: `docs/SSOT/contracts/DataDictionary.md`
- Diagnostic logging: `docs/DIAGNOSTIC_LOGGING.md`

Notes:
- `docs/SSOT/constants.json` is a reference snapshot, not a generator. Code must stay in sync manually.
- If you need planned or speculative features, see `docs/FEATURE_TRIAGE.md` (not SSOT).

---

## Morning night-type chart selection

Overview Sleep vs spacing and Trends Interval vs Sleep share a multiple-selection
morning night-type filter. All categories start selected. A night is included if
its exact saved morning category is selected; missing or unusable context belongs
to Unsure / unknown. Clear all shows no matching nights and explicit guidance to
choose at least one category. Select all restores every category. The selection
survives switching dashboard views or context basis during the model lifetime;
Reviewed shifts retains its independent filter. This display selection does not
edit check-ins, medication records, provider associations or stored/export values.

## Work-block context

[Work-block context contract](contracts/work-block-context.md) defines effective rosters, explicit attendance and reviewed sleep associations independently of wake scheduling.

## Domain Entities and Invariants

### Weekly wake schedule (DOSETAP-41, build 71)

- Weekly Schedule edits one seven-day draft. Each day means the date of waking,
  with an optional required wake time and separately confirmed work status.
  Fill selected days is a draft shortcut; it never assumes Monday/Wednesday/Friday.
  Go to day scrolls directly to a weekday. Only Save Schedule commits the draft. Leaving without saving changes no settings.
- On explicit save, the existing SQLite work/wake document also owns the weekly
  planner times. Work advisories use those times and retain dated exceptions.
  Existing preference-based planner times are shown for review before this first
  save; no enabled-day flag is inferred to mean working. Legacy warning/planner
  differences require acknowledgment. Opening alone performs no migration.
- Disabled wake requirements produce no wake deadline or bedtime calculation,
  including in Tonight and export. A deliberately set one-night planner override
  still takes precedence for that planner night; it does not change work status.
  Missing/invalid dates stay unresolved. Wake-date and DST resolution use the
  saved schedule timezone after consolidation, with next-valid/first-fold handling.
- Failed loads block saving; failed/stale writes retain the draft, report failure,
  and publish no success. One save retains the warning mode, timezone and dated
  exceptions. It never records medication, changes dosing windows or schedules alarms.

### Dose 1 reminder review (DOSETAP-71)

- Editing an existing Dose 1 in Edit Night Doses preserves that night's confirmed reminder interval and alarm choice. The corrected occurrence determines the deadline. Editing a dose must not change the usual preference.

- Dose 1 review separates the reported occurrence from its recording time and tonight's Dose 2 reminder interval. The reviewed interval uses the existing 165/180/195/210/225-minute choices; it does not change the medication window. Opening, cancelling, or selecting a preset writes nothing.
- A review challenge is single-use, bound to the current session identity and treatment date, and invalidated on backgrounding. Confirmation rechecks the session and existing dose before writing. Now is captured at confirmation; earlier occurrences must be finite, nonfuture and in the current treatment night. Other historical nights use History.
- The dose commits before alarm scheduling. New review metadata retains recorded-at time, source surface, and selected reminder interval. An optional usual-interval update occurs only after the dose commit; a tonight-only choice leaves the existing preference untouched. Existing records and schemas are unchanged.
- Alarm scheduling uses the reported Dose 1 occurrence plus the selected interval, not capture time. A past reminder target does not reject a reported taken dose; show the saved dose and scheduling error. Retry is alarm-only, bound to the still-active dose/session, and cannot record medication or revive a completed session's reminders.
- Dose-target work advisories use the confirmed interval retained on this session's Dose 1 record, with the existing usual-target fallback for legacy records. Snoozes and later alarm-only changes do not rewrite that confirmed target. A failed write retry preserves the initiating surface. A window-reminder failure keeps retry available even when the main wake alarm is verified.
- In-app review shows the exact target even when unverified, retains a failed write's confirmed occurrence for retry, and distinguishes verified alarm scheduling from saved medication. An invalid earlier date remains editable before confirmation is consumed. An eligible active/unlocked Dose 1 deep link presents the review directly; Flic directs the user to review in the app. Neither writes medication. Native UI and signed-phone delivery are separate validation gates.

- An unknown Dose 1 time is a report of administration without a usable time. Clear pending Dose 2 alarms and window reminders for that session, verify cancellation, and never use a storage placeholder to schedule, restore, retry or snooze them. Preserve a separate No alarm preference.

### Bedtime Dose 2 recording (DOSETAP-128)

- At bedtime the only optional question is how the person woke. Natural and Alarm are mutually exclusive and initially unanswered. Selecting either never records a dose. Ask timing and skip reasons and free-text notes in Morning Check-In only. Unanswered reasons stay absent. History corrections retain their review and audit requirements.
- For early or expired-window recording, show a concise warning and one continuous three-second hold confirming an already-taken Dose 2 and the displayed occurrence. An accessible, deliberate alternative must preserve explicit consent. Early release, drag away, dismissal, inactivity, changed selection or stale session cannot commit. Do not offer a prospective override of a closed window. A missed dose and a dose taken at an unknown time are different outcomes. Dismissal leaves the outcome unchanged.
- Early and Late share the same countdown and hold. A lift at exactly three seconds qualifies if the touch stayed valid, even if the system recognition callback has not arrived. Consume the touch only once. The countdown itself cannot save. Show interrupted holds and failed saves explicitly. Keep the confirmation on Tonight after the recording control disappears.
- Tonight owns recording sheets across layout and storage state changes. A failed save stays visible in the review. Show the result above scrolling content and announce it to VoiceOver when the review closes and the app is active.
- During a Tonight review or receipt, keep the current navigation container across rotation. Resume the normal width-based layout after dismissal. An alarm retry or change replaces the pending Dose 1 receipt with the current reminder result without recording another dose.
- Tonight owns both Dose 2 review sheets and their saved messages independently of the primary action. Inactivity cancels unused consent, including a pending handoff or an extra entry. Keep an in-flight save and any resulting failure visible through both inactive and background transitions. A subsequent background notification cannot dismiss the failure.
- An extra dose already taken has a separate review and single-use confirmation. It shares the continuous hold and accessible confirmation with the early and late reviews. Moving outside the control cancels the hold. Confirming an extra entry never replaces Dose 2.
- Default to Now, sampled at confirmation. Earlier tonight reveals 10, 15 and 30 minute shortcuts and a time picker. Never substitute the planned target. Recheck the active session, Dose 1 and prior outcome before writing. A historical record uses the actual timestamp, capture time, originating surface, wake answer and unrounded early/late status. A distinct missed / not taken action never infers administration.
- Work advisories preserve date-specific exceptions and require acknowledgment of the current schedule. Show adjustments only on request. An advisory alone cannot authorize medication logging. The ordinary in-window review, Morning Check-In and History remain distinct.
- In the ordinary in-window Dose 2 confirmation, earlier-time bounds and window membership are validated before consuming the single-use challenge. An outside-window earlier time never saves through the in-window form or bypasses the three-second safety hold; the user may return to an in-window time without losing valid consent or explicitly hand off to the three-second hold review. Any expired confirmation (from session change, window closure, schedule change, backgrounding, or commit) disables and replaces the confirm button with a fresh review action.

### Medication integrity and recovery (DOSETAP-129)

- Unknown time means a reported occurrence with no usable time. No ordering anchor may create an interval, prospective instruction, alarm, chart marker, spoken countdown, or early/late classification. Unavailable evidence is distinct from an empty night. This applies to Tonight, Timeline, Dashboard, Siri, Watch, exports and status announcements.
- Current-night History evidence must prevent a second ordinary Dose 1 across relaunch, including when there is no active session. Preserve independent past-night corrections. Failed or incomplete snapshot, ledger and precision reads suppress dependent commands and guidance. Never quarantine or cancel an alarm because a read failed.
- Undo is bound to the original medication record and session revision. A dependent extra dose invalidates Dose 2 Undo. Stale operations cannot delete another event, orphan a dependent entry or rearm an alarm.
- Encrypted backup creation and restore share a 100 MiB limit on the complete encoded file, including the Base64 payload and JSON metadata. An oversized export must fail before writing or sharing a file, preserving any existing backup and the live diary (DOSETAP-107).
- An interrupted encrypted restore must preserve verified rollback evidence until migration, application-level readback and integrity checks pass. Unresolved recovery blocks creation of an empty replacement. Reconcile alarm intent after restore without blindly replaying a silenced, snoozed, expired, opted-out or completed alarm. Report alarm status separately from the data restore and offer an explicit recovery action if intent is uncertain.
- A production upgrade preserves the Watch companion, command receipts, configured snooze ceiling and local SQLite container. No Watch override for early or late recording. Staging does not embed the companion.
- Phone diagnostic file retention and the file metadata it reads stay out of the Watch binary. The phone manifest covers its own files and metadata on a user-selected restore file. Check the manifests in the built bundles (DOSETAP-121).

### Privacy disclosures, local entitlements, and diagnostics consent (DOSETAP-121, DOSETAP-133)

- The Store packager adds a truthful `NSHealthUpdateUsageDescription` alongside the read purpose string because Apple validation returned 90683 for the HealthKit-enabled archive without it. HealthKit authorization still passes an empty set of types to share. No write access or background delivery is requested.

- Main local phone entitlements (`ios/DoseTap/DoseTap.Local.entitlements`) declare read-only `com.apple.developer.healthkit` and omit unused `com.apple.developer.healthkit.background-delivery`. HealthKit queries remain on-demand `HKSampleQuery` calls with no HealthKit writes or background delivery. `DoseTapStaging` (`DoseTap.Cloud.entitlements`) is unchanged by this local phone hygiene slice.
- In-app `About` / `PrivacyPolicyView`, `PRIVACY_POLICY.md`, and `docs/privacy-policy.html` stay synchronized with real production behavior: all eight read-only Apple Health categories (sleep analysis, heart rate, respiratory rate, HRV SDNN, resting heart rate, blood oxygen, sleeping wrist temperature, and breathing disturbances), paired Apple Watch (`DoseTapWatch`) WatchConnectivity snapshots and local watch cache/queue (with Watch app removal guidance and separate iOS unpairing backups), optional foreground Nearby iPad Dashboard transfers with explicit six-digit code confirmation and opt-in 30-day Apple Health sleep evidence, and support contact `support@dosetap.app`.
- Analytics and diagnostics consent copy in Setup (`PrivacyStepView`), Settings (`Privacy & Diagnostics` and `Clear All Data`), and `DiagnosticLoggingSettingsView` discloses before opt-in that both logs default to off, that the Setup toggle enables both On-Device Usage Diagnostics (`Documents/analytics_events.json`, capped at 1,000 entries) and Diagnostic Logging (Tier 1 safety/lifecycle events plus Tier 2 session context under `Documents/diagnostics/sessions/`, pruned after 14 days on launch), that no automatic upload occurs, how to disable or delete them separately, that unfinished Tier 3 controls remain hidden in Release, and that `Clear All Data` retains diagnostic files, local usage diagnostic files, exports, and Apple Health records.
- Keep the in-app policy readable offline and offer the public policy from the same screen. Explain user-chosen exports and paired transfers alongside local storage. Distinguish verifying that the OS scheduled a test alarm from hearing it on a locked phone. Refer to the diagnostic export by its actual Settings label (DOSETAP-121, DOSETAP-127).

### Dose completion and morning timing clarification (DOSETAP-67)

- A committed active-session Dose 2 taken/explicit-skip action cancels only the app-owned Dose 2 wake, follow-up and window reminder identifiers. Morning reconciliation performs the same cleanup before attempting the questionnaire write; a questionnaire failure never undoes that dose or reapplies it on retry. Historical-session completion cannot cancel the current session's reminders.
- Cancellation success requires system-alarm absence and pending/delivered notification readback. An unverified cancellation preserves the medication record and publishes persistent, session-bound alarm-status guidance owned above replaceable Tonight views so it survives sheet dismissal, primary-button removal, and compact/regular redraws. Retry rechecks the current storage-backed session, outcome, and committed event before cancelling reminders, refuses cancellation on storage read failure or stale/undone/replaced sessions, and never replays a medication write. Alarm open/stop never records a dose. Verification is local API evidence, not signed-phone acceptance.
- The morning exception question is shown only for early/late actual dose intervals, using shared unrounded timing classification; an alarm target is not a dosing-window boundary. In-window records show their interval without reconfirmation. Unanswered taken-reason values remain absent; explicitly selected Unsure remains an answer. Existing records are not rewritten.
- New live submissions omit timing reasons and notes that became inapplicable after a time/status correction; History edits preserve existing annotations. Cancellation warnings name the committed outcome: an explicit skip says skipped (not taken), never implying administration.
- Closing the morning form does not save a partial questionnaire. The control says Cancel (DOSETAP-92). After the first change, Cancel asks before discarding answers and swipe-down cannot close the form; an unchanged form closes directly. Pre-Sleep Check applies the same rule to Cancel, Skip for tonight and swipe-down; remembered settings filled on open are the starting point, not changes. A durable partial-draft/skip workflow remains separate work. General legacy context defaults, per-session window snapshots and dashboard/schedule cleanup remain open.

### Planned and actual sleeping setup (DOSETAP-70)

- Build 56 adds an explicit Use usual setup every night checkbox. Enabling it saves the displayed usual bed/people/pet/location setup and opts in to fill-only preparation of future new pre-sleep drafts. Existing logs and History are never auto-filled; disabling or forgetting stops future reuse without erasing history. Save as usual setup updates the preference independently of questionnaire submission. Draft preparation is a plan, not a submitted observation or an automatic morning Same as planned answer.
- Remember room setup now retains a separate room-only preference after a successful live pre-sleep save. A later blank room section cannot erase those saved choices. Room temperature, noise and non-medication sleep aids remain the allowlist. Current-night values take precedence; History and failed questionnaire writes cannot update the preference. Morning's existing room/equipment preference remains separate, with an accessible checkbox and explicit scope. Daily observations and consumption never automatically carry forward.

- Pre-sleep page 3 includes optional sleeping arrangement, shared-space detail, pets and usual/away sleep location. The setup is a plan, not proof of another person's presence. Missing, Unsure and Prefer not to answer remain distinct. No names, addresses, relationship details or clinical observer questions are collected.
- Morning lookup prefers the exact session identity. If no exact pre-sleep row exists, a date-placeholder plan from before session creation may be read only when the supplied treatment date resolves to that one canonical identity. Multiple sessions on a date, a wrong date, or an explicit blank/skipped row must not borrow a fallback plan. This read-only resolution requires no Dose 1 event and does not relink or rewrite questionnaires.
- A separately saved usual sleeping setup is offered as a visible suggestion, never a confirmed nightly answer. Applying it is explicit and fills only unanswered fields. Saving or forgetting the usual setup does not submit a questionnaire; History edits cannot change that preference. The room-setup toolbar action reveals page 3 and explains whether previous room settings were applied or unavailable.
- Morning shows only the matching session's completed pre-sleep plan. Same as planned requires an explicit action and stores a snapshot; Change records an independent actual arrangement. Unsure, Prefer not to answer and unanswered remain separate. A later pre-sleep correction cannot silently rewrite a saved morning snapshot. No prior morning presence, impact or factors carry forward.
- Optional morning impact is No noticeable effect, Helped, Disrupted, Both, Unsure or Not applicable. Noise, movement, schedules/alarms, care, pets, comfort and Other details apply only to Helped/Disrupted/Both; changing the impact clears hidden factors. Arrangement-specific shared-space detail is removed when no longer applicable.
- Additive version-1 records live in pre-sleep `sleepingSetup` and morning `sleep_environment_json.sleepingContext`, independent of the legacy room-details toggle. Source/normalized questionnaire transactions, History corrections and raw/normalized exports preserve them. Studio's existing raw-questionnaire detail/import path retains them; no new correlation score is introduced. Usual preferences are not a claimed full backup. Existing records stay unanswered; no migration invents prior answers. Medication, alarms, HealthKit and session-completion rules are unchanged.

### Fresh pre-sleep answers (DOSETAP-51)

- A new pre-sleep form may remember room temperature, noise setup and non-medication sleep aids only. The existing preference now says "Remember room setup". Intended sleep timing, daily stress/pain/notes, caffeine, alcohol (including None), food, exercise, naps, screen use and questionnaire dose-plan values are not copied from a previous night.
- "Use room setup" fills only unanswered room-setup fields; it must not erase current answers or replace existing room choices. Opening an existing log or a History correction preserves that log's original answers. No previous stored row is changed by preparing a new form.
- This slice removes cross-night answer copying. Substance-entry default quantities/times, optional amount entry, legacy adapters and unit migration remain follow-up work under DOSETAP-51/52; do not describe all consumption defaults as repaired yet.
- Apple Health data, medication records, alarm behavior and quick logs are unchanged by this repair.
- Saving an unanswered caffeine question preserves a missing answer in both the source questionnaire and normalized responses. Only an explicit None answer produces `pre.substances.caffeine.any = false`. Existing explicit answers remain unchanged; this repair does not relabel older stored None values as unknown.
- The caffeine form offers "No caffeine today" as an explicit answer. "Clear answer" and deselecting the last source return it to Not recorded, not None. The current answer is shown in text as well as through source selection.

### Independent and remembered pain entries (DOSETAP-61)

- Every pre-sleep pain-editor presentation carries one immutable request containing its entry and add/edit/reuse mode. Opening a saved pattern initializes all controls from that pattern on the first presentation; switching patterns or opening a new entry cannot retain another editor's state. Opening/cancelling records nothing and does not update saved preferences.
- An explicitly saved pre-sleep entry at 0/10 retains its area, side, sensations, pattern and notes and stays visible/editable. The calculated overall level may be None; that calculation never deletes entries. Only an explicit None selection clears the current draft's pain entries and legacy detail fields; it does not change remembered preferences. Zero is a recorded value, not an unanswered or missing observation. No historical rows are rewritten.
- Each pain-editor save records one area and side with its own intensity, sensations, pattern and notes. Add another pain creates an independent entry; it must not apply one set of sensations to every area.
- Remember this pain saves a reusable preference, not a nightly symptom observation. Saved pain patterns survive app restart, are independently removable, and open in the editor for review before being added to tonight. Cancelling or merely displaying a saved pattern records nothing. Forgetting a pattern does not delete past questionnaires.
- Using a saved pattern is not editing its matching nightly entry. If its area/side changes during review, the original nightly entry remains; only an explicit nightly Edit action supplies a replacement key.
- The live pre-sleep pain editor offers an explicit Remember for future nights option before Save. Saved-pattern review puts tonight's intensity first, retaining the saved area, side and sensations for adjustment. Each pattern still requires a review/save action for tonight; daily severity is not silently carried forward as an observation. History and morning editors do not change these preferences.
- Live morning Physical Symptoms offers the same saved pain preferences through Use this morning. Each selection opens a review with morning intensity initially Not recorded; choose 0–10 explicitly before adding it to the draft. Saved intensity and notes are not copied into the morning observation. Location, side, sensations and optional pattern are visible for review. Cancel adds nothing; selecting one pattern does not add others. Complete Check-In persists confirmed entries through the existing atomic source/normalized/symptom transaction and retains answers on failure.
- Morning saved-pattern cards omit historical intensity. An already-added area/side directs the user to Edit instead of reapplying that preference. Changing a saved review to an occupied morning area/side also disables Save with explicit Edit guidance, preserving the existing observation. Morning and History never write, forget or update saved patterns; History does not offer current preferences. Existing morning entries still reopen with their recorded intensity and notes. This is explicit reuse of the existing library, not the planned UUID identity, automatic recurring prompts or presence/absence redesign.
- Existing area/side identity and questionnaire exports remain unchanged. At most one entry per area/side is supported; distinct problems in exactly the same area/side need a future identity change. Saved preferences are not currently included in the clinical event export or a promised full backup. Confirmed nightly entries use the existing storage/export path.

### Caffeine amount units (DOSETAP-52)

- New caffeine amounts use a version-1 record with independent optional last/daily beverage volumes in US fluid ounces and caffeine masses in milligrams. One source (user-reported, label-reported, estimated or unknown) applies to the entered amounts; manual entries start as user-reported. No volume-to-caffeine conversion is performed. Missing amounts stay missing; explicit zero and fractional values are retained.
- Older `caffeineLastAmountMg` / `caffeineDailyTotalMg` fields have ambiguous semantics: prior UI entries used ounces and a legacy adapter fabricated 95. Preserve those raw numbers as legacy amounts with unverified units, not as new volume or mass. New normalized responses and reports must not emit the same number under both units. Old records are not bulk rewritten.
- Choosing caffeine alone does not invent amount or time. The Boolean legacy adapter records only the supplied yes/no/unknown caffeine answer. Missing details do not block completion. Entered amounts must be finite and nonnegative, with a daily total no smaller than the last amount when both exist. Unsupported record versions cannot be interpreted or saved as version 1. This is diary context, not a dosing or safety decision.

### Last food in pre-sleep logging (DOSETAP-50)

- Record the last food finish date/time, meal/snack/calorie-containing drink type, optional high-fat/oily Yes/No/Unsure answer, and optional notes (500 characters). Unrecorded is not fasting; Unsure is not No.
- Store an optional `lastFood` object in pre-sleep answers and additive `pre.food.last.*` normalized responses. Preserve legacy late-meal records without inferring fat content or treating them as a verified last-food record. Food observations never carry forward into a new night.
- Save and History correction use existing questionnaire transactions and provenance. Reject non-finite/future finish times relative to questionnaire occurrence, and overlong notes, without partial writes.
- Show the same fields in History review and exports. This is a diary entry, not dose eligibility, dose adjustment, alarm control, or a safe-to-dose indicator.
- Food guidance follows XYWAV prescribing information sections 2.4 and 12.3 (revised July 2025): at least two hours after eating; a high-fat meal affects exposure, but the label does not define an additional fatty-food wait. Source: https://dailymed.nlm.nih.gov/dailymed/drugInfo.cfm?setid=1e0ae43a-037f-42af-8e23-a0e51d75abe8.

### SleepSession

Identity and lifecycle are separate from calendar day grouping.

- Identity: `session_id` (UUID string). Medication mutations, including undo, annotations and time edits, use that identity. Date-only mutations reject multiple matching identities; legacy NULL/date identities remain supported.
- Grouping key: `session_date` (YYYY-MM-DD) computed by `sessionKey(for:timeZone:rolloverHour:)` with default rollover hour 18 (6 PM). See `ios/Core/SessionKey.swift`.
- While a session remains active, the published Tonight key is that session's saved grouping date across reloads, time changes, and medication writes. The wall-clock grouping date takes over only when no active session remains.
- Persistence: `sleep_sessions` table and `current_session` table (see `ios/DoseTap/Storage/EventStorage.swift`).
- Start: first event that requires a session (dose, snooze, sleep event, pre-sleep log linking) via `SessionRepository.ensureActiveSession(for:reason:)`.
- End: when morning check-in completes or when schedule fallback closes the session.

Closure rules (authoritative):
- Primary: `SessionRepository.completeCheckIn()` closes the active session and clears in-memory state. Invoked by `SessionRepository.saveMorningCheckIn(...)` when the saved check-in matches the active session.
- Fallback A (missed check-in cutoff): `SessionRepository.evaluateSessionBoundaries(reason:)` closes the session if `now >= cutoffTime(start)`.
- Fallback B (prep-time soft rollover): `SessionRepository.evaluateSessionBoundaries(reason:)` closes the session if `now >= prepTime` and session started before prep time.
- Startup may perform either fallback while the repository is initializing. Alarm cleanup receives the closing session's identity explicitly and must not reenter `SessionRepository.shared`.

Schedule settings used by rollover logic (from `UserSettingsManager`):
- `sleepStartMinutes` (default 21:00)
- `wakeTimeMinutes` (default 07:00)
- `prepTimeMinutes` (default 18:00)
- `missedCheckInCutoffHours` (default 4)

Safety constraints (authoritative):
- Dose 2 timing is classified from absolute elapsed seconds: 150 minutes inclusive through 240 minutes inclusive is in-window; before 150 minutes is early and more than 240 minutes is late. Negative or non-finite elapsed values are invalid. Display rounding must never determine eligibility, adherence, export status, or scores.
- Endpoint reconciliation (DOSETAP-15, 2026-09-07): the owner-requested inclusive upper endpoint replaces the prior exclusive contract. It implements the twice-nightly 2.5-to-4-hour interval in the [XYWAV prescribing information, sections 2.2 and 2.3](https://dailymed.nlm.nih.gov/dailymed/drugInfo.cfm?setid=1e0ae43a-037f-42af-8e23-a0e51d75abe8). Exactly 14,400 elapsed seconds is in-window; any larger interval is late. This does not change prescribed amounts, permit automatic medication recording, or equate in-window timing with medication effectiveness.
- Default target interval is 165 minutes (valid planner targets: 165, 180, 195, 210, 225).
- Session day grouping rolls over at 18:00 (6 PM) local time.
- Undo window is 5 seconds by default for dose/event actions.
- Elapsed time, an unanswered alarm, app foregrounding, or session rollover must never persist a taken, skipped, or missed medication outcome.
- An ordinary Dose 2 request opens an explicit record confirmation; the initial tap, deep link, or Flic action cannot commit it. Confirmation is single-use, bound to the active session and its Dose 1 timestamp, and invalidated when the app becomes inactive. Confirming rechecks the current timing and work-warning policy and captures the commit-time clock; a stale prompt must never supply an earlier alarm or request timestamp.
- The confirmation control says that it records a dose already taken. Cancel, dismissal, alarm open/stop, and backgrounding leave the medication record unchanged. The early warning plus hold-to-confirm remains its existing explicit confirmation path; retrospective and extra-dose confirmations also remain distinct. A work-warning acknowledgement alone does not replace ordinary Dose 2 record confirmation.
- `closed` is a calculated timing phase, not a persisted medication outcome. An unresolved record remains unresolved until the user explicitly records an occurrence that already happened or marks Dose 2 missed / not taken.
- Prospective Dose 2 actions are blocked after the configured window. A real occurrence remains recordable retrospectively with its actual timestamp; an occurrence outside the configured window requires an explicit accuracy warning and confirmation.

### DoseEvent

- Storage: `dose_events` table with `session_id` and `session_date`. See `EventStorage+Dose.swift` for `saveDose1/saveDose2/saveDoseSkipped/saveSnooze`.
- Event types (exact strings): `dose1`, `dose2`, `extra_dose`, `dose2_skipped`, `snooze`.
- Dose index rule: `doseIndex = (count of dose events in session) + 1` where count includes `dose1`, `dose2`, `extra_dose` only.
- Dose 2 late flag: `is_late = true` if `doseIndex == 2` and `timestamp > dose1 + maxInterval`.
- Retrospective Dose 2 records persist `entry_mode = retrospective`, `recorded_at_utc`, and the initiating `surface` in metadata while keeping the event timestamp equal to the actual occurrence time.
- Extra dose rule: `doseIndex >= 3` only. Timer expiration never changes dose index.
- An ordinary Dose 2 command must never be promoted to `extra_dose` because another surface committed first. Repository and storage preconditions require an explicit extra-dose confirmation.
- Extra dose does not update `current_session.dose2_time`.
- Active-session dose writes must keep `dose_events` and `current_session` consistent in one SQLite transaction. Only a typed committed result may update in-memory state or trigger success feedback; open/full-disk/corruption/statement/commit failures fail closed with retry guidance. The write boundary, failure taxonomy, and restart invariants are specified in `docs/SSOT/dose-state-persistence.md`.
- Pre-Sleep accepts two independent, optional prescribed amounts in whole milligrams. Opening or saving a form must never supply a default, infer a missing amount, round an amount, or derive doses from a total or ratio. Preserve existing plan fields on unrelated edits. Editing an amount clears superseded legacy total and ratio metadata. Planned amounts never confirm actual intake.
- A displayed recorded dose time must never imply or substitute a pre-sleep planned amount or default amount when the event's own recorded `amount_mg` metadata is absent or invalid. Tonight session summaries display only explicitly recorded positive finite `amount_mg` metadata; morning reconciliation and night dose editors start optional amount fields blank and unconfirmed without prefilling a plan or default, and time-only records emit no actual `amount_mg` in summaries, reports, or exports without explicit confirmation.
- The optional Morning and Edit Night Doses amount fields accept whole milligrams as ASCII digits without grouping, signs, decimal separators or units. Permit surrounding whitespace. Never strip punctuation, clamp or round an entry to create an administration amount. Empty amounts remain unknown. Reject malformed nonempty active fields before any medication write, including when only the second field is invalid. Preserve drafts through dose swaps and moves. A displayed value may use locale grouping.
- Timeline, Tonight, VoiceOver, and blocked commands describe recording an existing dose or a planned window. No status card directs the user to administer a medication. A plan is separate from an actual amount. The Release sleep timeline only invites connections that are available in this build (DOSETAP-121, DOSETAP-133).
- An unfinished previous night is reviewable after cold launch without occupying tonight's dose slots. On compact screens at accessibility sizes, keep the wake label, time, and pre-sleep action legible without splitting words or time components. Keep the action reachable by scrolling. At accessibility text sizes the morning footer keeps a short missing-record reminder and the completion control in view. The full explanation remains in the scrollable questionnaire and is spoken with the reminder (DOSETAP-103).
- In Edit Night Doses, preserve the original instant, including seconds, for each untouched occurrence. Changing an amount or the other clock must not reclassify the interval. Preview, validation and saving use the same timestamps (DOSETAP-133).
- Active Morning review uses one checked, complete medication history bound to this night. If unavailable, withhold dose claims and corrections, retain independent answers and allow retry. Show the applicable optional reason even after a bedtime skip or a compact summary. An unanswered question is absent. Record explicit Unsure only when selected. Bind reason and notes to the applicable outcome and preserve existing historical annotations (DOSETAP-128, DOSETAP-133).
- Preserve existing morning-only timing notes when editing an unrelated answer. A deliberate note edit or removal is distinct from a missing annotation. Validate editable nonempty amounts even before an estimate time has been chosen. Do not persist a valid first field if an enabled second field is malformed (DOSETAP-133).

Code references:
- `SessionRepository.setDose1Time(_:)`
- `SessionRepository.setDose2Time(_:isEarly:isExtraDose:entryMode:recordedAt:surface:reason:reasonNotes:)`
- `SessionRepository.loadDoseEvents(sessionId:sessionDate:)`
- `EventStorage+Dose.saveDose2(timestamp:isEarly:isExtraDose:isLate:entryMode:recordedAt:surface:reason:reasonNotes:sessionId:sessionDateOverride:)`

### SleepEvent

Sleep events are stored as free-form strings in `sleep_events.event_type`. The Quick Log buttons are the only authoritative source of event names for the app UI.

- Storage: `sleep_events` table with `session_id` and `session_date`.
- Inserted via `SessionRepository.insertSleepEvent(...)` (used by `EventLogger.logEvent(...)` in `ios/DoseTap/EventLogger.swift`) or via `SessionRepository.recordWatchSleepEvent(...)` for watch-originated events (`bathroom`, `water`, `wake_temp`, `lights_out`).
- Watch-originated sleep events use the watch `command_id` as `sleep_events.id`, check for existing rows before writing so duplicate deliveries never overwrite later user edits, and record watch attribution in the additive `watch_command_receipts` table without altering `sleep_events` columns.
- There is no enforced canonical enum for UI event strings in the app target; `InputValidator` provides a whitelist for deep links only.

Current Quick Log event names (from `UserSettingsManager.allAvailableEvents`):
- Bathroom
- Water
- Snack
- Nap Start
- Nap End
- Lights Out
- Brief Wake
- In Bed
- Anxiety
- Dream
- Heart Racing
- Noise
- Temperature
- Pain

### Morning Check-In

The section menu scrolls to sleep quality, night context, morning functioning, symptoms, or notes. A current check-in also offers Dose review, which jumps to the dose card whether it appears before or after sleep quality. History answers do not offer this shortcut. Choosing a section preserves the current answers.

- DOSETAP-51 remembered morning setup: both the saved-settings path and prior-check-in fallback may restore only the therapy device, room temperature, noise setup and sleep aid. They do not restore daily outcomes, symptoms, therapy use/compliance, stress, notes, work context or clinical answers. Room/equipment choices remain inactive until their current-morning section is selected. Remembering setup remains optional; switching it off does not clear this morning's answers.
- Newly saved morning preferences contain only those four setup fields. Legacy preference payloads are read through the same whitelist without rewriting historical check-ins. Explicit existing-night/History editing still loads that night's answers. The existing fixed rating and Boolean defaults remain a known limitation; removing cross-night copying does not make every untouched control an unanswered observation. Optional-answer/schema work, substance defaults and caffeine unit handling remain separate follow-ups.

- DOSETAP-67/61 symptom-selection repair: Physical Symptoms includes localized pain, headache, stiffness, soreness, reflux, restlessness and bathroom urgency. Opening that section does not require a localized pain entry to complete the questionnaire. The separate pain editor still validates an entry before adding it. Failed questionnaire writes retain the same error/retry behavior.
- In new or explicitly edited morning answers, deselecting Headache removes its severity, location and migraine-like fields from the saved physical payload and normalized responses. Hidden headache values cannot affect the current derived pain burden; disabling the whole physical section excludes its current payload and burden. Other selected symptoms and localized pain entries remain intact. Opening an editor does not rewrite old rows. Existing History correction provenance is unchanged.
- With no localized entries, new/edited payloads omit localized pain type and intensity rather than saving the editor's defaults. Legacy `pain.any` remains the physical-section flag, not a measured pain count; existing scales/default-origin limitations are unchanged. These repairs add no clinical scale, medication action or schema migration.

- DOSETAP-67 questionnaire-intent repair: missing Dose 1 starts unselected and Dose 2 starts Leave as-is, including an existing skip. Opening or ordinarily saving a morning form does not add, replace or annotate medication records. Unanswered medication status remains unrecorded, not skipped. Explicitly selected retrospective reconciliation is still supported; separating it into its own reviewed action remains planned. Questionnaire reason answers stay questionnaire data unless included in an explicitly selected new dose/skip action. Existing medication reasons and occurrence times are not overwritten by default questionnaire values.

- Storage: `morning_checkins` table.
- Save path: `MorningCheckInView` -> `MorningCheckInViewModel.toStoredCheckIn()` -> `SessionRepository.saveMorningCheckIn(...)`.
- When saved for the active session, check-in closes the session: `SessionRepository.completeCheckIn()` -> `closeActiveSession(...)`.
- If morning answers derive symptom events, the morning source row, normalized check-in submission row, and derived symptom replacement commit in one SQLite transaction. Failure in any one of those writes rolls back the source row save.
- Only a confirmed questionnaire commit may dismiss the morning form, save reusable settings, or complete its session. Failure keeps the draft visible with retry guidance; previously committed explicit medication reconciliation is not undone or described as rolled back. The save stays bound to the form's night/identity, never a newly active session.
- A readable saved check-in suppresses the matching incomplete-night reminder, including legacy date-keyed check-ins when that date identifies only one session. Ambiguous dates do not let one check-in hide another identity. Record-change notifications refresh the reminder without requiring a relaunch. No old rows are rewritten by reminder selection.

### NapEvent

Naps are implemented as paired sleep events, not a separate table.

- Start: sleep event named "Nap Start".
- End: sleep event named "Nap End".
- Pairing is done in History (`SelectedDayView.napIntervals`) by pairing the next "Nap End" after a "Nap Start".
- If a start has no end, History shows "Nap in progress". There is no guard preventing multiple overlapping naps.

### HealthKit

- Awakening counts: the [reviewed awakening-count contract](contracts/reviewed-awakening-counts.md) defines forthcoming completed-episode counts, incomplete evidence, Dose 2 subsets and denominators. It is not implemented count behavior. Current primary-episode `wakeCount`, WHOOP disturbances and quick-log counts retain separate meanings; see the [source/consumer audit](../review/2026-09-12-awakening-count-review.md). Builds 46/48 already provide reviewed dose/sleep durations and episode inspection.

- Shared reviewed-night projection, DOSETAP-56: successful current-input provider checks also produce a versioned, read-only `ReviewedNightSleepProjection`. It carries reviewed bounds, generation time, coverage, conflict duration and chronological sleep/awake/unmeasured/conflict bands without raw sample or source identifiers. Adjacent bands of the same state are joined; provider sample boundaries and stage changes do not create awakenings. The original provider snapshot and stage detail remain intact. Invalid bounds, malformed observations or a generation time before window review cannot produce a projection. Empty and all-awake results remain distinct. This is an in-memory consumer contract, not a saved report, completed marker calculation or replacement for existing chart/export totals. Consumers must honor the loader's invalidation rules; serialization does not certify that a snapshot is still current. Export redaction and chart/report adoption remain open.

- Reviewed-night provider check, DOSETAP-56: an optional action in Wake & Next Day queries Apple Health only for an unchanged, saved window whose current local assessment is checked, with the HealthKit preference enabled. Read the selected identity, full dose rows, saved outcome, other reviewed windows and nap markers together before the query and again after it. Changed, unreadable or newly invalid inputs discard the provider result; cancellation discards it too. A disabled preference does not request access or query data.
- The result retains the queried window, current local assessment, check time and conflict-aware provider snapshot. Empty observations remain unavailable; observed all-awake coverage can show zero sleep. Show sleep, awake, unmeasured and conflicting minutes separately, using the existing consensus calculation. A returned snapshot for different bounds is rejected. This is a point-in-time check, not continuous provider monitoring, durable import, permission proof or a new source for existing chart/export totals. Editing bounds, local record notifications, preference changes and leaving the active view clear the displayed check. Wider DOSETAP-57 marker/chart adoption and shared report integration remain open beyond the delivered reviewed durations and Timeline inspection.

- Reviewed-window assessment, DOSETAP-56: recheck saved bounds against current medication rows, other saved reviewed windows and recorded nap markers. A missing window stays missing. Invalid/contradictory doses, a taken dose outside `[start,end)`, overlapping reviewed identities, ambiguous/incomplete overlapping naps or unreadable evidence require review. The storage adapter uses the existing dose-alias canonicalizer without rewriting rows. Skipped outcomes must have finite, nonfuture timestamps at or after Dose 1, but are not taken doses subject to the window bounds. Missing Dose 2 does not mean skipped and does not itself invalidate an observation window. Missing nap endpoints are never filled from the clock, session closure or another session's events.
- The assessment is read-only and recalculated on request; it never edits the saved window or medication records. All ledger event timestamps must be finite and nonfuture; snoozes require one Dose 1 and cannot precede it. Snoozes and correction audit events are not administrations and do not need to lie inside the observation window. A `checked` result means these local boundary checks passed at that assessment time, not that provider coverage is complete or that a dosing action is appropriate. Unknown nap endpoints conservatively require review when their possible interval could overlap the window. It is not a durable validity certificate; future async provider consumers must recheck current input snapshots before publishing results.
- Assessment reads use a SQLite read snapshot and fail closed on statement, decoding or partial-read errors. Bundle exports read and decode shared window/nap evidence once for their selected nights in one assessment snapshot; no cache survives the batch. Per-night snapshot failures affect that night's assessment, not other readable nights. Unreadable shared evidence still prevents checking saved windows; a separately verified absent window stays missing. Nap timestamp parsing accepts supported ISO formats without substituting the clock. Wake & Next Day shows the saved assessment and reasons, refreshes after record changes, and offers a manual recheck. Changed drafts do not inherit a saved-window check. Collected-night JSON/CSV and Studio carry the assessment version/status/reasons and assessment UTC time; the time uses existing safe-report redaction. No raw record identifiers enter these new report fields. Other diary saves remain allowed; an assessment warning does not alter medication, alarms or existing sleep totals.

- Bounded evidence reconciliation, DOSETAP-56: the opt-in query retains original sample bounds/category, sample UUID, source bundle/name/revision, optional device description, provider timezone metadata and query receipt time before clipping. These records stay in the returned snapshot, not a new persisted ledger or public export. Missing metadata is not inferred. Query receipt time is not consumption, sleep onset or permission proof.
- `SleepEvidenceResolution` uses a conservative consensus policy for bounded queries only. Compatible unspecified-asleep and one detailed sleep stage may agree; differing detailed stages, sleep versus awake, and a known classification overlapping an unknown category remain conflicts. In-bed evidence is context, not a competing sleep/awake classification. Conflicted slices contribute to unmeasured time, never sleep or awake. Raw observations remain available for review; no source is ranked by name or claimed more accurate. Duplicate/reordered evidence cannot change measured durations or conflict intervals. Existing primary-episode charts and the legacy post-dose estimator retain their existing policies until consumer integration.
- The conflict-aware result carries resolved slices with supporting sample IDs, conflict duration, coverage and a derivation version. The coverage-only adapter uses those resolved slices. No query result is persisted or used to update dose/alarm/session state. Fresh bounded queries reflect currently returned provider samples; durable deletion/revision reconciliation, saved-window versus dose/nap/session validation and cross-screen/report integration remain open.

- Reviewed night window, DOSETAP-56: the existing night-outcome diary may hold an optional `reviewedSleepWindow`, independently of final awakening. Its version-1 record stores stable session identity, absolute start/end, explicit user-review source and review time, entry timezone and that zone's UTC offsets at both bounds. Entry timezone records how the dates were reviewed, not proof of the person's location during sleep. Finite, ordered, past bounds and matching session identity are required. Existing records without this field remain unanswered.
- Window saves use the existing night-outcome transaction and stale-snapshot checks. Correcting or clearing an existing window requires a reason and retains it in prior answers. Other diary edits and explicit Dose 2 wake recording preserve the window. No dose, alarm, active-session, provider record or final-awakening answer is created or changed by window entry. Source/nap/session conflicts still need resolution before these bounds drive treatment-night totals; saving a window alone does not certify those inputs.
- A Dose 2 wake-answer write validates the resulting diary against its supplied entry time before commit. A backdated occurrence cannot substitute for a later entry time if that would invalidate already reviewed observations. Failure rolls back the pending dose and wake write together, leaving the prior diary readable; no timestamp is silently moved forward.
- Wake & Next Day exposes optional window entry with both date/time bounds, entry-zone label and explicit review confirmation. Suggestions from actual Dose 1 and an answered final wake are drafts only; no current-clock/session-lifetime fallback is saved as a night window. Cancel saves nothing. Unchanged saved bounds keep their original review metadata; changed bounds need fresh confirmation. Clearing retains correction history. The versioned collected-night JSON, CSV and Studio reports carry the reviewed window separately from all sleep estimates, with timestamp/entry-zone redaction in safe Studio reports. Existing charts and sleep totals are unchanged pending source/conflict integration.
- Bounded interval coverage, DOSETAP-56: `SleepIntervalCoverage` measures caller-supplied absolute start/end instants, clipping and unioning all eligible recorded intervals without a largest-cluster filter. It reports sleep, awake, classified coverage and unmeasured time separately. Empty coverage is unavailable with missing sleep/awake totals; fully observed awake time is valid zero sleep. Invalid/non-finite windows are rejected. This utility does not choose or persist a treatment-night window.
- `HealthKitService.fetchSleepCoverage(from:to:)` is an opt-in bounded query using overlapping samples, including samples that begin before the requested start. It delegates to `fetchSleepEvidence(from:to:)` and the consensus policy above, excluding unresolved conflicts, in-bed and unknown categories from classified coverage. Wake & Next Day's saved-window check uses the rich evidence query and rejects malformed observations or mismatched returned bounds. Existing primary-episode queries, charts and export totals are unchanged; durable source reconciliation and shared consumer/report integration remain open under DOSETAP-56.
- The existing post-Dose-2 estimator delegates interval arithmetic to this shared utility while preserving its awake-over-asleep overlap rule, optional result and existing coverage-gap display tolerance. New coverage status itself discloses any positive unmeasured interval. Source conflict resolution must happen before calling this measured-interval utility; it is not an accuracy policy.
- Boundary correction, DOSETAP-56: the existing primary-episode summary uses the last observed asleep end for its final-wake estimate, not the end of trailing awake/in-bed observations. It retains a separate observation end and records whether contiguous awake evidence supports that boundary or it is only a last-observed-sleep-end estimate. This remains a primary-episode summary, not a reviewed treatment-night total.
- Unknown HealthKit sleep categories remain unclassified and retain their raw category value in adapter segments. Valid unspecified-asleep remains sleep. Unknown observations cannot supply asleep/awake duration; in-bed-only and unknown observations do not become awake chart bands. Raw-category preservation is not yet a complete sample/source revision ledger.
- Equal-priority normalized slices choose the lexically first source display name and then lowest raw category value. This stable tie-break makes reordered identical evidence reproducible; it is not a source-accuracy ranking or full conflict/provenance resolution.
- Derivation metadata identifies this boundary correction separately from older unversioned reports. Full reviewed-night aggregation, durable source reconciliation and wider marker adoption remain planned in `docs/plans/2026-09-09-sleep-timing-calculation-addendum.md` under DOSETAP-56/57. No medication, alarm or session mutations are introduced.

- HealthKit status lookup must not block repository or UI initialization. Synchronous provider status calls run away from the main actor; until they return, the app preserves its unresolved status and medication screens remain usable.

- Preference: `UserSettingsManager.healthKitEnabled` (user intent).
- Authorization: `HealthKitService.authorizationStatus` and `HealthKitService.isAuthorized` (system grant).
- The app must treat these as separate states. Preference may be ON when authorization is missing, and UI must prompt without clearing preference unless explicitly disabled.

Code references:
- `ios/DoseTap/HealthKitService.swift`
- `ios/DoseTap/HealthKitSettingsView.swift`

---

## State Machines and Transitions

### Dose Flow State Machine

States (from `DoseWindowPhase` in `ios/Core/DoseWindowState.swift`):
- `noDose1`
- `beforeWindow`
- `active`
- `nearClose`
- `closed`
- `finalizing` (wake final logged, awaiting check-in)
- `completed`

Key transitions:
- `noDose1` -> `beforeWindow`: Dose 1 taken.
- `beforeWindow` -> `active`: 150 minutes elapsed since Dose 1.
- `active` -> `nearClose`: remaining <= 15 minutes.
- `nearClose` -> `closed`: more than 240 minutes elapsed since Dose 1. This transition performs no medication write.
- `active|nearClose` -> `completed`: Dose 2 prospectively recorded or Dose 2 explicitly skipped.
- `closed` -> `completed`: the user explicitly records an occurrence that already happened or marks Dose 2 missed / not taken.
- `any` -> `finalizing`: wake final logged; check-in pending.
- `finalizing` -> `completed`: morning check-in submitted.

Snooze rules (authoritative):
- Snooze is enabled ONLY in `active` phase AND `snoozeCount < maxSnoozes` (default 3).
- Snooze is disabled in `nearClose` phase (remaining < 15 minutes) regardless of count.
- Snooze is disabled in all other phases (`noDose1`, `beforeWindow`, `closed`, `completed`, `finalizing`).
- All surfaces (UI buttons, Flic, deep links) MUST use `DoseWindowContext.snooze` enum to enforce these rules — not manual boolean checks.
- Persistence MUST also fail closed if there is no open active session with Dose 1, if Dose 2 is already taken, if Dose 2 is skipped, or if session rollover closes the session during snooze preflight.

Skip rules (authoritative):
- Skip is enabled only in `active`, `nearClose`, and `closed` phases.
- Skip is blocked in `beforeWindow` with the canonical reason `Dose 2 window has not opened`; no route may mutate state before the window opens.
- `DoseRegistrationPolicy.evaluateSkip` owns eligibility for every surface. `DoseWindowContext.skip` derives its presentation state from that same policy.
- A committed skip event records the initiating `RegistrationSurface` in its metadata when the action came through the coordinator.

Deep link authorization rules (authoritative):
- State-changing deep links (`dose1`, `dose2`, `snooze`, `skip`, `log`) require the app to be in the foreground and protected data to be available.
- A Dose 2 deep link after the window closes is blocked as a prospective action and directs the user to the in-app historical record flow. Extra-dose actions require confirmation UI before persisting.
- `log` deep links are for sleep and quick-log events only. Dose names such as `dose1`, `dose2`, `extra_dose`, `dose2_skipped`, and `snooze` must be rejected by `log` and routed through the dose action links.

Transition table (subset):

| Current | Trigger | Guard | Writes | Next |
| --- | --- | --- | --- | --- |
| `noDose1` | Record Dose 1 | confirm a dose already taken | `saveDose1` + `dose_events` + apply reminder choice | `beforeWindow` |
| `beforeWindow` | Record Dose 2 already taken | early warning and deliberate hold or accessible equivalent | `saveDose2(is_early)` + cancel alarms | `completed` |
| `active` | Record Dose 2 | confirm a dose already taken | `saveDose2` + cancel alarms | `completed` |
| `nearClose` | Record Dose 2 | confirm a dose already taken | `saveDose2` + cancel alarms | `completed` |
| `closed` | Record Dose 2 already taken | Now or earlier time reviewed, warning confirmed by deliberate hold or accessible equivalent | `saveDose2(actual_time, entry_mode=retrospective)` + cancel alarms | `completed` |
| `active\|nearClose\|closed` | Skip Dose 2 | none | `saveDoseSkipped` + cancel alarms | `completed` |
| `active` | Snooze | open active Dose 1 session, no Dose 2, no skip, count < max | `saveSnooze` + reschedule alarm, rollback if alarm fails | `active` |
| `any` | Wake Final | none | `insertSleepEvent(wake_final)` | `finalizing` |
| `finalizing` | Submit Check-In | none | `saveMorningCheckIn` + `closeSession` | `completed` |

ASCII diagram:

```
noDose1
  | takeDose1
  v
beforeWindow --(150m)--> active --(<=15m left)--> nearClose --(>240m, no write)--> closed
   | takeDose2 (early override)        | takeDose2                       | record actual occurrence
   v                                   v                                 | or explicitly mark missed
completed <----------------------------+---------------------------------+
   ^
   | skipDose2
   |
finalizing --(check-in complete)--> completed
```

Code references:
- `DoseWindowCalculator.context(...)`
- `DoseRegistrationPolicy.evaluate(...)`
- `DoseActionCoordinator.takeDose1(...)`
- `DoseActionCoordinator.takeDose2(override:...)`
- `DoseActionCoordinator.recordDose2Occurrence(at:warningConfirmed:...)`
- `DoseActionCoordinator.snooze(...)`
- `DoseActionCoordinator.skipDose(...)`
- `SessionRepository.setDose1Time(_:)`
- `SessionRepository.setDose2Time(_:isEarly:isExtraDose:)`
- `SessionRepository.incrementSnoozeIfActive()`
- `SessionRepository.skipDose2()`

### Session Rollover State Machine

States:
- `active` (session open, end_utc == nil)
- `finalizing` (wake final logged, check-in not completed)
- `closed` (end_utc set)

Transitions:
- `active` -> `finalizing`: wake final logged.
- `finalizing` -> `closed`: morning check-in saved.
- `active|finalizing` -> `closed`: missed check-in cutoff reached.
- `active|finalizing` -> `closed`: prep-time soft rollover reached.

ASCII diagram:

```
active --(wake final)--> finalizing --(check-in submit)--> closed
  |                                   |
  | (prep time)                       | (missed check-in cutoff)
  +-------------------------------> closed
```

Code references:
- `SessionRepository.setWakeFinalTime(_:)`
- `SessionRepository.completeCheckIn()`
- `SessionRepository.evaluateSessionBoundaries(reason:)`
- `SessionRepository.closeActiveSession(at:terminalState:reason:)`

---

## Event Flow (UI -> Domain -> Storage -> Diagnostics -> UI)

Dose 1 example:

```
CompactDoseButton.takeDose() (ios/DoseTap/Views/CompactDoseButton.swift)
  -> DoseActionCoordinator.takeDose1()
    -> DoseRegistrationPolicy.evaluate(...)
    -> SessionRepository.setDose1Time(_:) (ios/DoseTap/Storage/SessionRepository.swift)
      -> EventStorage.saveDose1(...) (ios/DoseTap/Storage/EventStorage+Dose.swift)
      -> DiagnosticLogger.logDoseTaken(...) (ios/Core/DiagnosticLogger.swift)
      -> SessionRepository.sessionDidChange.send()
         -> UI redraw via Combine subscription
```

Dose 2 retrospective example:

```
ExpiredDose2ResolutionSheet (ios/DoseTap/Views/SessionSupportViews.swift)
  -> DoseActionCoordinator.recordDose2Occurrence(at:warningConfirmed:...)
    -> DoseRegistrationPolicy.evaluateRetrospectiveDose2(...)
    -> SessionRepository.setDose2Time(actualTime, entryMode: .retrospective, recordedAt: ...)
      -> EventStorage.saveDose2(..., entry_mode: retrospective) (ios/DoseTap/Storage/EventStorage+Dose.swift)
      -> DiagnosticLogger.logDoseTaken(..., doseIndex: 2, isLate: true)
      -> sessionDidChange -> UI updates
```

Sleep event example:

```
Quick Log button (ios/DoseTap/Views/QuickEventViews.swift)
  -> EventLogger.logEvent(...) (ios/DoseTap/EventLogger.swift)
    -> SessionRepository.insertSleepEvent(...)
      -> EventStorage.insertSleepEvent(...)
      -> DiagnosticLogger.logSleepEventLogged(...)
      -> sessionDidChange -> UI updates
```

---

## Navigation and Layout (Adaptive)

The app uses an adaptive navigation pattern based on horizontal size class:

- **Compact** (iPhone portrait, iPhone landscape): Swipeable `TabView(.page)` with a custom `CustomTabBar` at the bottom. 5 tabs: Tonight, Timeline, History, Dashboard, Settings.
- **Regular** (iPad, large iPhone landscape): `NavigationSplitView` with a sidebar listing all 5 sections. The selected section's content appears in the detail column. Each tab's view uses `NavigationStack` for internal push navigation.

Environment key `isInSplitView` (from `AdaptiveLayouts.swift`) signals child views whether they are embedded in a `NavigationSplitView` detail column. When `true`, child views skip their own `NavigationView`/`NavigationStack` wrapper since the split view provides the navigation context. When `false` (default, compact), they wrap themselves.

Wide-layout adaptations:
- **Dashboard**: 2-column `LazyVGrid` when `isWideLayout` (already present).
- **Tonight**: Side-by-side layout — dose controls on the left, quick event log on the right — when `horizontalSizeClass == .regular`.
- **History**: Side-by-side calendar picker (left) and selected day detail (right) on iPad.
- **Timeline/Settings**: Benefit from wider content area; no structural change needed.

Compact iPhone tabs retain independent navigation ownership across appearance changes and page swipes. Changing appearance must preserve each navigation header without transferring navigation items between tab controllers. This presentation fix does not change diary records or reminders.

At accessibility text sizes, insights headings and recorded-night counts use separate leading-aligned rows. Standard text retains the horizontal header and existing metric layout.

Compact History insights use one row of four metrics at standard text sizes, with wrapping labels. Larger accessibility text and detailed definitions use fewer columns. Tonight uses one outer horizontal inset and no duplicate tab-bar spacer. The ready-for-tonight layout, including a previous-night reminder and the weekly summary, should fit a standard portrait phone without incidental scrolling. Scrolling remains available for smaller screens, larger text, additional logs, and safety warnings; controls and warnings must never be clipped to force a fit.

Tab selection is synced between compact (TabView `$urlRouter.selectedTab`) and regular (sidebar selection `$urlRouter.selectedTab`) layouts. Deep links work identically in both modes.

All five tabs use native navigation headers, with inline titles on compact screens. The shared toolbar places the theme quick switch at the leading edge and current-page capture at the trailing edge. Capture is available in Timeline Live and Review, including empty states. History's record editor and Dashboard's refresh/sync controls remain contextual actions beside capture. Timeline's separate review-summary capture stays in the Review content. Tonight keeps its session date and dose/alarm information below the header. Titles remain below the system status area, and scrolling stays available for larger text.

At accessibility text sizes, the insights summary places its heading and recorded-night
count on separate, leading-aligned rows so neither competes for horizontal space.
Standard text retains the horizontal header and existing metric layout.

Code references:
- `ios/DoseTap/ContentView.swift` (adaptive root)
- `ios/DoseTap/Views/AdaptiveLayouts.swift` (environment key, sidebar, helpers)
- `ios/DoseTap/URLRouter.swift` (`AppTab` enum, `selectedTab`)

---

## Appearance

The shared theme control cycles appearance on tap and offers the three named
appearances through a native menu on long press. Choosing an appearance and then
switching tabs must preserve the navigation headers and the running app; theme
selection does not change medication records or reminders.
Each compact tab retains its own navigation identity across appearance updates;
changing appearance must not transfer a navigation item between tab controllers.

### Automatic Night Mode (DOSETAP-48)

- Automatic Night Mode is enabled by default and can be disabled in Settings → Theme. It changes DoseTap's appearance only, not device brightness, Focus, alarms, or medication state.
- A committed Dose 1 in the open active session enables the existing red/amber theme until that treatment night's Sleep Plan `Wake by` instant (including its nightly override). Dose 2, skips, and brief wakes do not end it. Explicit final wake, session closure, or removing/undoing Dose 1 ends it early.
- The saved manual appearance is preserved during automation and restored at wake-up. Selecting a theme manually overrides automation for that session, including across app restart; the next session can automate again. Turning automation off restores the saved appearance; turning it back on explicitly resumes eligibility.
- Launch, foreground, committed session changes, and the visible clock reconcile appearance from current session state. Historical-only records and failed/unconfirmed medication actions cannot start it. While visible, the wake boundary is checked once per second; after suspension it is checked on foreground, without requiring background execution.
- Quick Log events and all dosing confirmation/hold behavior remain unchanged.
- The in-app Dose 2 alarm uses the active theme background and a single Night Mode filter. Its warning and three controls remain reachable by scrolling at large text sizes. Stop acknowledges the alarm. Record Dose 2 opens review. Neither action records a dose on its own (DOSETAP-90, DOSETAP-93).
- Night Mode also applies to Tonight's presented sheets (Pre-Sleep Check, morning check-in, medication and daytime entry, dose review and resolution sheets) and the in-app alarm screen. These are separate presentations that do not inherit the root filter (DOSETAP-93). System confirmation dialogs keep system styling.

## Time Boundary Model

- All timestamps are absolute `Date` instants stored as ISO8601 strings.
- `session_date` is a grouping key derived from `sessionKey(for:timeZone:rolloverHour:)` with default rollover 18 (6 PM). It is not the session boundary.
- Cross-midnight rule: events after midnight remain in the open session until it is closed by morning check-in or fallback cutoff.
- Interval math uses absolute timestamps with a single midnight rollover allowance. See `TimeIntervalMath.minutesBetween(start:end:)` in `ios/Core/TimeIntervalMath.swift`.
- Timezone changes: `SessionRepository` listens for time change notifications and reloads state via `updateSessionKeyIfNeeded(reason:)`.
- Late watch sleep-event delivery: offline bathroom and quick-log events from `DoseTapWatch` preserve their original watch `occurredAt` timestamp and are evaluated against the iPhone's current timezone and 18:00 rollover key through `WatchSleepEventSessionPolicy` (attaching to the matching active session, closed session within `[start - 1 h, end + 5 min]`, or rejecting cleanly for iPhone History review). See [Watch companion contract](contracts/watch-companion.md).

---

## Independent medication entry (DOSETAP-74)

When checking for duplicate logs within five minutes, review [Provigil and modafinil](https://www.dailymed.nlm.nih.gov/dailymed/drugInfo.cfm?setid=0391f182-1958-9fef-a944-53b229ce99e7) together. Review [Nuvigil and armodafinil](https://dailymed.nlm.nih.gov/dailymed/drugInfo.cfm?setid=a69631d0-1263-769e-b232-4ab9160e0fa3) together as a separate pair. The pending list, saved entries and final transaction use the same pairs. Keep the reported name, amount and time on every entry. Distinct formulations stay separate.

Preset foundation: `MedicationPresetRevision` is a validated, immutable DoseCore
contract for patient-entered oral-solid label details. It keeps release profile
separate from tablet/capsule form, preserves multi-strength components and uses
checked decimal milligram arithmetic. A prescribed preset is not an
administration. The corresponding confirmed snapshot requires separately supplied
actual components and occurrence evidence; unknown occurrence remains absent.
The independent ledger stores immutable revisions and confirmed snapshots without
night links, and schema5 exports carry exact payload strings outside date groups.
Settings now offers explicit preset capture and prior-record review; audited
corrections remain follow-on work. The
existing manual medication and nighttime dose paths remain unchanged. See the
[preset contract](contracts/MedicationPresets.md) for scope and remaining wiring.

The first capture slice adds a direct Medications entry point on Tonight,
independent of its nighttime review/dose state. It records a reported amount and
occurrence through the existing medication ledger. Medication selection honors the configured medication list and starts
with no amount or time mode selected; Now captures the instant when added to the
review list, Earlier requires an explicitly reviewed date/time. Save confirms the
visible list. Opening, selecting and cancelling do not record administration.

New general-medication writes do not attach themselves to an active night.
`session_date` remains a grouping key; nullable `session_id` remains absent across
restart. Existing historical links are preserved, not repaired. Stable draft IDs
make identical retries idempotent; an ID reused for changed content is rejected.
Duplicate review compares absolute occurrences and complete reviewed row snapshots
across date boundaries, separate
from retry idempotency. Invalid/future times, unknown medication IDs and nonpositive
or unrepresentable amounts are rejected before writing. Failed reads/writes do
not become success. Routine diagnostics omit medication identity and amount.

This is reviewed manual logging using the existing whole-milligram catalog, not
the forthcoming one-tap prescription preset workflow. Versioned presets,
components, unknown-time outcomes, audited Undo/Edit and groups remain planned in
[the daytime treatment roadmap](../plans/2026-09-25-daytime-treatment-roadmap.md).
Nighttime medication recording continues through its existing confirmations.

## Durable quick logs and general medication entry (DOSETAP-3/39)

Quick Log availability is independent of the Dose 2 dosing window. A saved event
starts only that event type's configured duplicate-tap cooldown. Both Tonight
and Timeline Live show the remaining wait in text and accessibility value, and
refresh eligibility from the current clock, including after foreground return.
The cooldown does not create a dose or change medication eligibility. An
unresolved save failure retains its separate retry/discard guidance. The owner
report of intermittent untappable controls is tracked under DOSETAP-72;
simulator verification does not establish its exact phone cause.

Quick-log success, list insertion, cooldown and haptics follow a committed SQLite write. A new active session and its first quick log commit together. Failed writes leave both absent. Final wake and its finalizing state also commit together. Failed manual entries retain their fields. Ordinary quick taps retain their occurrence for an explicit same-session retry until the session changes or the diary is replaced. A failed final wake requires fresh confirmation. Medication names remain outside the quick-log route.

General medication entries report storage failure separately from duplicate review. The picker retains unsaved entries and explicit duplicate consent, removes only committed entries from a partially saved batch, and dismisses only when every entry commits. Retrying a failed batch must not replay its saved prefix. These entries do not change Dose 1/2 state or alarms. Deletion/edit failure handling, export preservation and staging sync acceptance remain separate work.

Siri and Shortcuts require local device authentication before reading dose status or logging a sleep event. Sleep shortcuts use the same event logger and cooldowns as Tonight. Final wake requires explicit confirmation. DoseTap refreshes the treatment day and checks the medication record before and after the prompt. A changed session, replaced diary, unreadable record or cancellation prevents the write. A deep link or Flic gesture can only direct the user to confirm Wake Up in Tonight.

Once final wake is saved for the current Dose 1, DoseTap verifies removal of the night's Dose 2 reminders. If verification fails it keeps the wake and warns the user. Reconciliation and Snooze cannot rearm that ended night. A wake before a later Dose 1 cannot cancel the new night's reminders. This action leaves medication outcomes and future reminder preferences unchanged.

On relaunch, Tonight uses the loaded session's own first dose to identify eligible wake events. Earlier observations stay in History. Removing the last eligible wake from an open night clears both finalizing markers in the same database transaction as the deletion. If another eligible wake remains, the latest one still applies. A failed transaction leaves the observations and markers intact. Clearing sleep observations preserves the medication record and does not reopen a closed check-in.

History updates the active night's wake markers in the same transaction as adding, moving, changing the type of, or removing a final wake. A wake at or after a backdated Dose 1 still counts when Dose 1 is entered second. Corrections on a different night leave the active night alone. After a saved correction, an eligible final wake triggers cancellation checks. Removing the last eligible wake prompts a reminder review without scheduling an alarm.

The Tonight events list opens that same editor for a final wake. Removing a final wake requires the editor's review. Generic swipe delete and undo cannot bypass that review. Changing Dose 1 to skipped or changing its time recomputes the wake markers in the edit transaction, including corrections to both doses together. If the corrected Dose 1 falls at or before an existing final wake, DoseTap checks cancellation before considering any replacement reminder. When a saved final wake and an unknown first dose time coexist, cancellation verification belongs to that wake. An unknown dose time cannot schedule an alarm. The editor passes the saved result directly to Tonight so the warning state never depends on the wording.

Tonight shows cancellation as confirmed only after checking the current wake, system alarms and scheduled notifications. An unverified cancellation from Tonight, History or Siri offers a cancellation-only retry. The session, first dose, wake and diary revision must still match. Restarting the app requires a fresh check.

When a single verified Dose 1 row explicitly records an unknown time, its storage sort key cannot hide an earlier final wake on that night. Keep cancellation tied to that wake even when the same edit records or skips Dose 2. A measured later Dose 1 still supersedes a prior wake. Duplicate cleanup excludes final wakes. Active History edits that end reminders require cancellation readback for the system alarm and pending and delivered notifications. Morning Check-In carries the saved result's severity, message and icon through both correction forms.

Settings retains a single Theme selector. Increase Contrast is an iPhone accessibility setting. Sound and haptics remain available independently of Dose Notifications. Granting notification access reconciles the active session with its saved reminder choices and time limits. Denial leaves the switch off and points to iPhone Settings.

An unreadable dose history prevents a new supply estimate. The supply screen offers a read retry even without an active order reminder. Retrying history does not request notification permission. Previously scheduled estimate-based reminders remain unverified until the history can be read.

The iPhone Store edition keeps the alarm schedule, the session-specific No alarm choice and the initial alarm event identifier with the protected diary preferences. A boolean restore guard remains available during startup to block scheduling before protected storage can be verified. An unreadable choice requires a retry. Ordinary notification authorization and AlarmKit authorization are checked separately.

## Manual daytime check-ins (DOSETAP-58)

Tonight's Daytime check-in card and History → Daytime check-in offer a manual
check-in. Each save creates an independent
observation, even when another check-in exists that day. An explicit 0 is a
rating. Unsure, skipped and incomplete responses retain no numeric value.
Current or explicitly remembered occurrences retain their original time and
timezone. Optional setting, activity and notes are user reported.

History correction appends one immutable revision with a reason. It preserves
the original occurrence, observation ID, source links, context and prompt
provenance. A stale correction cannot replace a newer revision. Save success
follows SQLite commit, and a failed commit retains the exact pending revision
for retry. Recording and correcting do not create a treatment night or modify
medication or alarms. The reminder planner can read the build-108 ledger and
keeps observed wake, workday and off-day rules, quiet hours, and prompt outcomes
distinct. A clock-time reminder can reuse a prompt only from its current
schedule. Due prompts from previous schedules remain in history.
The reminder starts disabled. After the user enables and saves it, the app
schedules local notifications for the verified queue horizon and records each
prompt's outcome; planned times alone do not establish delivery, and physical
delivery remains an owner-observed gate.

Schema initialization creates every diary collection, so all source tables and
payloads are retained on fresh and upgraded databases. A database with a missing
or extra diary collection is unreadable for full manual export, and reset refuses
collections it does not own. History → Diary records opens each original record.

## Missing overnight dose timing and morning dose audit (DOSETAP-34, DOSETAP-103)

A reported Dose 1 with unknown time can accompany an estimated Dose 2. Preserve both precision labels. Compare the order and classify the interval only when both occurrence times are available. A missing Dose 1 still blocks a Dose 2 backfill. A sorting timestamp must never trigger removal of an unknown-time pair during reload.

For iPhone review and Insights (DOSETAP-124, DOSETAP-133), count an explicitly reported administration even when its time is unknown or approximate. Only a unique, exact occurrence for that slot can supply a measured endpoint or an unqualified clock time. An estimate may appear as an estimate in diary review. Use the effective row's top-level precision after a correction. Historical metadata in the audit trail cannot supply or override a time. Legacy records without a precision marker remain eligible. History labels each prior correction using that prior row's precision. Never prefill a replacement exact time from a non-exact row.
The iPad companion follows the same rule. Retain source identifiers and time precision on review. Qualify estimated clocks visually and for accessibility. Only exact endpoints may contribute to spacing or classification (DOSETAP-124, DOSETAP-133).

On-Time and average interval share the same set of strictly positive, exact Dose 1 and Dose 2 pairs from a single unambiguous night. Report no timing data for an empty set. Keep the recorded-night count, dose completion and explicit Dose 2 wake answers independent of timing coverage. An extra dose or orphan Dose 2 cannot supply Dose 1. Timeline, weekly spacing, dashboard replay, nap comparisons and automatic sleep matching use exact dose endpoints. Withhold the interval-based night score when a primary time is unknown or approximate.

Morning Check-In pins a top **Last Night's Doses** audit card whenever Dose 1 or Dose 2 is missing or flagged (early, late, estimated, or unknown-time); complete in-window nights collapse to a one-line summary.

Morning reconciliation supports four explicit choices for a missing dose:
1. **Took · approximate time** — requires an explicit approximate occurrence bounded to the target treatment night (`time_precision = "approximate"`). Selecting this choice alone without confirming an estimate leaves the dose unrecorded.
2. **Took · time unknown** — records that the dose was taken without fabricating a clock time (`time_precision = "unknown"`). Counted for dose counts and bottle supply, and excluded from exact measured interval and adherence analytics.
3. **Skipped / No medication tonight** — records an explicit omission (`dose1_skipped` for no medication tonight, or `dose2_skipped` for Dose 2 skipped), deducting 0 g from bottle supply.
4. **Leave unrecorded** — leaves the dose unrecorded (never implying skipped) and flags the night as **Needs review** in History.

The date picker is a draft until Use this estimate is confirmed, and is bounded to the target treatment night. Clearing it leaves the dose unrecorded. Prefilled dose amounts are not persisted as confirmed `amount_mg` facts unless explicitly edited or confirmed by the user. A Dose 2 estimate outside the window requires a separate accuracy confirmation; changing either estimate clears that confirmation. Morning Check-In and History offer **This was Dose 2** when a night contains one timed Dose 1 and no other dose outcome. **Save both doses** moves that entry to Dose 2 at its saved time and adds the explicitly reported earlier Dose 1 with approximate or unknown time. Both rows and the matching active session commit together. Cancel leaves the ledger intact. Other existing outcomes require explicit History correction. A remembered Dose 2 cannot create or infer Dose 1. The morning check-in does not schedule medication reminders from an estimate.

## Storage and Persistence Truth

Build 67 (DOSETAP-73) adds reporting-only dose timing review. Zero/reversed
occurrence intervals remain in source evidence but are excluded from ordinary
spacing fields, with `nonpositive_dose_interval` shown in Review Issues and JSON.
Eligibility is specific to dose spacing; unrelated sleep summaries remain usable.
Manual Settings exports use archive schema 6 (export 3.1). The Studio ZIP and
Excel workbook include the original records from the independent daytime,
prompt, nap, physician-review, work-context and dashboard collections. History
provides access to those records, with manual authoring and correction for daytime check-ins. Each source row keeps
its stored identity, revision and column types outside the nightly date groups.
A recorded zero, a missing answer and an absent row are distinct. A fresh
installation starts with empty diary collections. A partial
independent schema, an unrecognized user table or an unreadable original must
stop the full manual export with an error. Full manual
sharing requires review because these records may contain personal notes.

Scheduled ZIPs remain schema 5 and declare their local subset explicitly.
They omit independent diary records and provider enrichment. Studio and the
workbook projection accept earlier supported schemas and the schema-6 manual
archive. Neither an export nor the History route establishes full
app restoration or parity with the build-108 authoring and reminder workflows.

### Companion dose evidence (DOSETAP-124, DOSETAP-133)

Both iPad projections and Studio distinguish a reported administration with
unknown time from a missing dose or an explicit skip. Keep original IDs,
metadata and stored timestamps for inspection. Only known occurrences may
supply clocks, replay points, spacing or dose-linked sleep boundaries.
Studio keeps the existing JSON event layout for older readers. In events.csv
the appended time_precision field labels unknown times, occurred_at_utc stays
blank for those rows and timestamp_stored_utc preserves the source text.
Readers also honor precision in legacy details. Session bounds, reminders and
a stale interval review cannot replace an explicitly unknown occurrence.

Studio export 2.9/schema 4 derives sessions.csv and doseTimingReview from the same
finalized JSON source selection as Excel. Historical target/window values remain
unavailable; current settings never fill them. Schema 4 requires updated Studio:
older readers reject it instead of replacing a blank target with 165 minutes.
No SQLite, medication, alarm or historical-record writes occur.

Build 66 adds a readable Dose Summary and Medication Log, with shared source/summary
dose reconciliation and explicit missing timing metadata. No historical dose
amounts or medication windows are inferred.

Build 62 adds **Export Excel Workbook** in Settings. The styled, sortable XLSX
uses the finalized Studio export snapshot, preserving original-source identities,
missingness and unresolved-date exclusions. Excel table filters apply to their
own sheets; Overview has fixed reporting periods. Original Studio ZIP export
remains available. See the [Excel workbook contract](contracts/ExcelWorkbook.md).
Build 63 reduces intermediate XML packaging memory without changing workbook
contents or schema. Implementation and phone/Excel/accessibility acceptance are
separate evidence.
Build 64 repairs workbook contrast with explicit light backgrounds for dark-text
cells, notes, blank placeholders and table bands. Body formats remain distinct
from the implicit Normal style. Existing row colors can travel with sorted
records; source values and schema are unchanged.

Studio export 2.8/schema 3 (DOSETAP-13 / DC-07) preserves conflicting date groups as raw
records instead of requiring an editable single-session identity. A checked,
read-only source inspection emits `identityResolution` and original typed
`rawSourceRecords` for session metadata and questionnaires. Multiple identities,
identities spanning dates, or multiple source questionnaires with no authoritative
selection produce `raw_only`: all ledger/source rows remain, but selected dose
times, questionnaire/context summaries, collected-night calculations and derived
CSV rows are withheld. Matching Studio excludes these dates from derived analysis
and reports the preserved/excluded count. Source availability is independent of
summary availability. Actual read failures still abort export. Export never repairs,
relinks or deletes records; existing editing and medication guards are unchanged.
Schema 3 uses the required root `dateGroups` array instead of `sessions`. Older
Studio requires `sessions` and must reject the intact archive before publishing
analytics. Matching Studio reads schema 3 and legacy schema 1/2, and rejects mixed
or unknown root layouts. Updating only a numeric version would not protect old
consumers. Standalone source CSVs do not carry this safety contract.

Manual export failures identify the failed step and, when available, the treatment date and stored-record error detail. Free-space advice is shown only for a reported disk-full error; identity conflicts and read failures are not described as insufficient space. A failed export publishes no archive, changes no clinical records, and retains the existing retry action. The error type name is not evidence that failure injection was enabled.
The share sheet is presented by the completed archive item itself, so the first
export cannot present an empty sheet while waiting for separate file-list state.

Studio export 2.7 (DOSETAP-13, bounded DC-05) adds optional request-scoped
`whoopEnrichment` metadata for manual exports: independent sleep/recovery
statuses (`not_attempted`, `completed`, `failed`), optional returned-record
counts, eligible-night count and attempted UTC query bounds. Completed retrieval
with zero records is different from failure; counts describe the provider query,
not exported nights or measurement denominators. Recovery failure retains usable
sleep. Cancellation aborts export instead of becoming failed/partial enrichment.
Fixed warnings explain missing/failed fetches without raw server errors. Disabled,
disconnected, empty-session and invalid-range guards record not-attempted reasons.
Older and local/scheduled archives may omit the metadata; absence stays not captured.
The local snapshot warning still says enrichment was not fetched. Studio retains
new and unknown status strings and original archive bytes; existing warning views
show fixed messages. Fetch status does not alter source selection, sleep episode
filtering, clinical records, consent or analytics. WHOOP same-date selection and
live provider/phone acceptance remain open.

Studio export 2.6 (DOSETAP-13/56, bounded DC-05) retains Apple Health biometrics
when no eligible primary sleep summary exists, while omitting sleep, stage,
awake, WASO, in-bed and awakening-count numeric summaries. Missing sleep is not
zero. Received intervals, source labels and independently observed bedtime remain
separate evidence; this does not widen the existing provider query/episode filter.
Usable primary episodes retain existing measured zero values. Sleep-metric
provenance is emitted only for present measurements. Matching Studio reads absent
total/count values as missing, excludes them from facts/denominators and displays
its unavailable placeholder. Existing Health-object precedence also applies to
sleep stages/report columns: missing Health sleep is not silently filled from
WHOOP. WHOOP's own fields remain available. Older numeric archives are unchanged;
older Studio decoders require an update for newly omitted fields. No SQL migration,
provider-policy change or whole-backup/phone acceptance is implied.

Studio export 2.4 (DOSETAP-13) preserves stored general-medication units,
formulation, session identity, offset, duplicate confirmation and original
occurrence/creation timestamp text. Current medication configuration must not
reconstruct historical facts. Inventory export reads every stored snapshot with
its ID and medication name; its notes remain unchanged and source is a separate
column. These two export reads reject unreadable rows/SQLite failures instead of
publishing a partial result. They do not certify other export reads or a complete
database backup. Older Studio bundles retain missing provenance as missing.

Successful Studio exports from 2.5 (DOSETAP-13) preserve every dose/sleep event
for each stored treatment date in raw JSON, normalized JSON and events CSV, including its table,
row ID, nullable session ID, original occurrence text, nullable creation text,
color and unchanged metadata/notes. Normalization changes only event vocabulary.
Missing source metadata stays missing. Creation is not proof of recording time;
explicit `recorded_at_utc` remains in dose metadata when supplied. The legacy
`deviceTime` / `device_time` date alias remains for compatibility; `sessionDate`
/ `session_date` is the explicit grouping key. Checked reads reject unreadable
occurrences and query errors. Per-date summaries and whole-export snapshot
consistency remain separate acceptance work; this is not a full backup. Dose ledger
reads accept absolute ISO occurrences with or without fractional seconds and sort
by the parsed instant; existing History identity and complete-read guards remain.

Persistence is local SQLite via `EventStorage`.

Settings → Manage History → Clear Tonight's Events removes recognized sleep and quick-log entries for the active session. It preserves doses, check-ins, reminders, historical sessions and unrecognized legacy rows. With only a date available, clearing is limited to legacy rows for that night. The change is published after the event deletions and their sync tombstones commit together. A failed clear displays a retry message.

Reset failure behavior is defined in [Storage initialization and reset](storage-initialization-and-reset.md). Database deletion must commit before preferences, active-session state, alarms or reminder intent are cleared. This bounded reset does not delete external provider data.

The executable schema is `EventStorage.createTables()` in `ios/DoseTap/Storage/EventStorage+Schema.swift`, including the SQLite `user_version` and internal `schema_migrations` ledger. `docs/DATABASE_SCHEMA.md` and `docs/SSOT/contracts/DataDictionary.md` contain the field-by-field inventory and must move with that source. Do not duplicate mutable schema versions, table totals, or partial table lists in this overview.

Symptom source identity:
- `pre_sleep_logs` and `morning_checkins` remain the source rows for questionnaire context.
- Structured pain entries in those source rows derive rebuildable `symptom_events` using `source + source_record_id + source_entry_key`.
- Editing, clearing, syncing, or deleting a source row must replace or clear that row's derived symptom events and rebuild `symptom_summaries`.
- Pre-sleep and morning source-row writes, normalized `checkin_submissions` writes, and derived symptom replacement or clearing must commit in the same local SQLite transaction. Partial source-only or symptom-only commits are invalid.
- Once a morning form's medication reconciliation commits, later questionnaire retries must not repeat it or overwrite newer medication corrections. The retained form replaces medication controls with a saved-status explanation; further medication changes use History. Questionnaire answers remain editable for retry.

CloudKit delete tombstones:
- CloudKit-tracked deletes must enqueue the matching `cloudkit_tombstones` row in the same local SQLite transaction as the local row delete.
- Verify the number of rows changed immediately after writing the queue record. The offline iPhone edition skips the queue entirely. Its local undo still checks the event identity, current session, diary revision and affected local row.
- If tombstone queueing fails, the local delete must fail closed and leave the local source row in place.
- Remote sync imports call delete paths with tombstone queueing disabled to avoid echoing inbound remote deletes back into the outbound queue.

Data retention:
- App restart: data persists.
- App uninstall: iOS deletes the sandbox; all local data is lost.
- Manual export: Settings -> "Export Data (CSV)" writes a file to Files.
- Shipping `DoseTap` target: CloudKit is disabled by build configuration and uses local entitlements.
- `DoseTapStaging` target: a quarantined CloudKit implementation exists for validation. Hosted round-trip, conflict, privacy, and delete-convergence evidence remain open; it is not a shipping backup guarantee.

---

## Manual history and reviewed corrections (DOSETAP-47)

- History exposes Add / Correct Records for the selected treatment night, even when no record exists. Manual entry records an occurrence already past; it is never permission to take medication now. Apple Health and WHOOP observations remain read-only.
- History also exposes the full pre-sleep and morning questionnaires for the explicitly selected treatment night, including nights without dose records. Each add/correction requires a reviewed past occurrence time, reason, and confirmation; the actual submission time is retained separately. Existing answers and their prior revisions are preserved in questionnaire provenance. Conflicting identities or concurrent changes fail closed. Questionnaire-only saves do not reconcile medication, write remembered defaults or wake overrides, schedule alarms, or complete the active session. Cancel leaves both questionnaires and medication unchanged.
- Dose 1, Dose 2, explicit missed/not-taken outcomes, and extra doses may be added or corrected with an actual timestamp, a reason, and explicit confirmation. Early/late occurrences remain recordable with an accuracy warning, not an arbitrary retrospective interval cap. Future or reversed timestamps and contradictory/duplicate primary outcomes are rejected. Dose 1 is never inferred from Dose 2.
- An erroneous medication row may be removed from the effective record only after review. Its original contents remain in a non-dose `history_correction` audit event. Removing a row does not mean skipped; dependent doses must be corrected first. Replacements preserve original metadata and correction chains.
- The standard CSV includes the medication event ledger and metadata, including extra doses and non-dose correction evidence, instead of only primary-dose projections. This still is not a whole-project backup.
- A save is tied to the reviewed session identity and original rows. Stale or ambiguous reviews fail without writing; no date-only fallback may select another session. Empty-night entries create an isolated historical identity, never a new active session.
- Manual quick-log events are available for the selected past night, not just the preceding 24 hours. Failed writes keep the editor open. Medication and sleep history changes publish only after transaction commit.
- Historical edits do not reopen sessions or affect unrelated alarms. An edit to the active medication record invalidates pending consent and reconciles its alarms from the updated state; a saved record and a failed alarm side effect must be reported separately.

## Dose 2 wake and next-day diary (DOSETAP-49)

- Explicit Dose 2 wake method is Natural, Alarm, Other or Unknown; backup-alarm setup is an independent optional answer. Natural waking before a backup alarm remains Natural. Alarm delivery, snoozes, timestamps and missing answers never imply a wake method or a medication event.
- Dose 2 confirmation offers mutually exclusive Natural / Alarm checkboxes, initially unanswered. Selecting, cancelling or backgrounding does not persist a choice or record medication. The confirmed dose and its selected wake answer commit in one transaction, including early-hold and retrospective occurrence entry. The morning check-in and History review the same `night_outcome.v1` answer, not a duplicate morning-only answer; final morning awakening remains a separate question.
- Undo removes only the wake answer linked to that Dose 2 confirmation. The ledger, active snapshot, wake correction and prior answers commit together. A replacement with no answer cannot inherit the undone choice. A separately corrected wake answer requires review before removing Dose 2. See [medication persistence](dose-state-persistence.md).
- A session-bound night-outcome submission records wake details, optional final awakening, following-day Workday/Day off/Unknown, and an optional personal 0–10 sleepiness rating with assessment time. It does not replace the legacy 1–5 morning-questionnaire field or represent a validated clinical score. Epworth is not a per-night outcome.
- Outcome saves cannot write medication, finish a session, or schedule alarms. Stale dose/session or outcome snapshots fail without writing. Revisions retain prior answers and require a reason when an already answered value is changed; filling an unanswered field is a new observation. History exposes the same diary for an existing selected night.
- Estimated sleep after Dose 2 sums the union of recorded asleep intervals clipped between the actual second dose and final awakening, subtracting recorded awake intervals. It does not count elapsed time, in-bed time or provider totals as sleep segments. Missing segment data is unavailable, never zero. Coverage gaps remain unmeasured and are disclosed; WHOOP totals alone cannot supply this estimate.
- The natural-versus-alarm comparison shows medians, usable sample counts and expandable middle-50% ranges, with Other/Unknown visible separately and an explicit following-day filter. Missing outcomes remain distinct from confirmed skipped/missed doses. Descriptive differences are not medication-effectiveness or causation claims.
- Comparison groups use the explicit session-bound wake diary only. Legacy morning-questionnaire wake fields may be carry-forward defaults and cannot distinguish an explicitly reconfirmed answer; they remain preserved but are not silently treated as verified wake-method observations. Older nights can be confirmed through History.
- Studio uses the version-1 collected-night Dose 2 wake answer for wake labels, tags, cohorts, trend counts and report calculations. Unknown, unsupported versions and nights without a recorded Dose 2 cannot become Natural or Alarm from legacy fields or alarm diagnostics. Other remains distinct. Legacy context stays available in raw exports for review.
- A recorded following-day Workday, Day off or Unknown answer overrides Studio's legacy work/off context for grouping and filters. Older bundles without this answer retain their separate legacy context; it is not filled into the diary. Natural-wake scoring requires a recorded Natural or Alarm answer. Unanswered/Other wake methods do not enter that score or its denominator.
- Studio's older composite timing score remains an exploratory legacy measure, not a validated outcome or dosing/driving recommendation. Its existing 1–5 questionnaire inputs are not replaced or combined with the personal 0–10 sleepiness rating or post-Dose-2 sleep estimate. Timing reports disclose that distinction and carry the collected diary fields alongside the legacy score, with the same redaction rules as the night CSV.
- History's Natural Wake percentage also uses explicit Dose 2 wake answers, dividing Natural by answered Natural/Alarm/Other nights. Unknown and unreadable answers do not enter that denominator. No answered nights is unavailable, not zero; a zero-snooze night is never assumed to be a natural wake.

## Known Limitations (Truth, Not Plans)

- Recent owner-reported Dose 2 actions did not reach the retained durable-write path. Prospective commit-gated writes and diagnostics are implemented, but reviewed recovery and signed-device registration/restart evidence remain open under DOSETAP-34 and DOSETAP-38.
- Apple Health authorization, no-data, real-data, and same-night cross-screen parity still require signed-device verification under DOSETAP-10.
- The app displays the current named timezone, but historical rows do not yet persist complete named-zone provenance. Physical timezone-change and DST evidence remain open under DOSETAP-37.
- Whole-project Clear All Data and content-equal backup/restore are incomplete. Export must not be described as a full backup until DOSETAP-39 closes.
- Live WHOOP OAuth, token refresh, approved-account data, and production token-exchange handling remain unverified.
- Nap overlap is not prevented. Pairing uses the first start with the next end.
- Sleep event `event_type` strings are not normalized across every UI and deep-link path.

---

## HealthKit Interaction Diagram

```
User Settings Toggle
  -> UserSettingsManager.healthKitEnabled (preference)
     -> HealthKitService.checkAuthorizationStatus()
        -> isAuthorized

If preference ON and not authorized:
  -> HealthKitService.requestAuthorization()
  -> Update isAuthorized
  -> If authorized, keep preference ON and allow queries
```

Code references:
- `HealthKitService.requestAuthorization()`
- `HealthKitService.checkAuthorizationStatus()`
- `HealthKitSettingsView` (Settings)
- `LiveSleepTimelineView` (Timeline)

---

## Alarm and Notification System

### Notification Identifiers (Canonical)

All session-scoped notification identifiers use the `dosetap_` prefix. These are defined in `AlarmService.NotificationID` and mirrored in `SessionRepository.sessionNotificationIdentifiers`.

| Identifier | Scheduled By | Purpose |
| --- | --- | --- |
| `dosetap_dose2_alarm` | `AlarmService.scheduleDose2Alarm(at:dose1Time:)` | Primary wake alarm at the absolute target deadline |
| `dosetap_dose2_pre_alarm` | `AlarmService.scheduleDose2Alarm(at:dose1Time:)` | 5-minute pre-alarm warning |
| `dosetap_followup_1` | `AlarmService.scheduleDose2Alarm(at:dose1Time:)` | Follow-up alarm +2 min |
| `dosetap_followup_2` | `AlarmService.scheduleDose2Alarm(at:dose1Time:)` | Follow-up alarm +4 min |
| `dosetap_followup_3` | `AlarmService.scheduleDose2Alarm(at:dose1Time:)` | Follow-up alarm +6 min |
| `dosetap_second_dose` | `AlarmService.scheduleDose2Reminders(dose1Time:)` | Dose 2 window opening reminder |
| `dosetap_window_15min` | `AlarmService.scheduleDose2Reminders(dose1Time:)` | 15-minute window closing warning |
| `dosetap_window_5min` | `AlarmService.scheduleDose2Reminders(dose1Time:)` | 5-minute final warning (critical) |

Cancellation:
- `SessionRepository.cancelPendingNotifications()` cancels all identifiers in `sessionNotificationIdentifiers`.
- `AlarmService.cancelAllAlarms()` cancels the same set via `UNUserNotificationCenter`.
- `AlarmService.cancelWakeAlarms()` cancels only the wake-alarm role group.
- `AlarmService.cancelDose2Reminders()` cancels window reminder identifiers specifically.

### Verified Scheduling and Absolute-Deadline Semantics

- Medication alarm intent is an absolute `Date`, not a wall-clock time that moves when the device timezone changes.
- The persisted reconstruction record includes Dose 1, the absolute wake deadline, the origin and last-reconciled named timezones, snooze count, verification flags, and expected request IDs.
- Calendar triggers use the target timezone's fixed UTC offset at each requested instant. This disambiguates the repeated daylight-saving fall-back hour; the named timezone remains recorded separately as provenance.
- `scheduleDose2Alarm` and `scheduleDose2Reminders` return a typed result. A group is marked scheduled only after every required request is added and the exact pending set, trigger instant, fixed offset, and named-zone provenance are verified.
- A partial add or verification mismatch rolls back the entire affected role group. Denied or undetermined authorization fails closed and is visible through `lastSchedulingError`.
- Persisted verification flags are not treated as runtime proof after launch. App activation, significant-time changes, timezone changes, and manual retry reconcile persisted intent against actual pending requests.
- The alarm indicator displays the absolute deadline, the last reconciled named timezone, degraded scheduling status, and a manual retry action.
- Snooze uses the later of the current target and the action time as its base. The complete interval must fit before or at the existing final 15-minute boundary. Background notification completion follows the awaited action on both success and failure. After a verified active-night deletion, neither a stale in-app wake deadline nor a scheduled system alarm may survive (DOSETAP-133).
- Undo of a snooze is bound to its original, still-future deadline. Persist the intended transition before changing the ledger. Never move an alarm if the ledger rejects Undo. Restart or Retry must select the schedule matching the verified active session and snooze event, without replaying a diary write.
- Undo of a recorded or missed Dose 2 restores the last verified effective deadline and snooze count, including after the initial deadline has passed. Bind the evidence to the exact session, outcome revision, prior snooze and reminder choice. Never invent a replacement deadline or re-enable a disabled or acknowledged wake. Surface missing evidence or failed restoration. The phone and Watch display the configured snooze limit (DOSETAP-133).
- Unresolved snooze and outcome Undo records stay inert through startup, foreground and read failures until the checked ledger identifies the committed side. A verified reload or alarm retry can resolve them in the same process. After a legitimate edit or snooze reversal, bind the recovered schedule to the revised Dose 1 and current snooze depth. A past original target must never erase later verified reminders. Preserve stale-session rejection and never replay a medication action during alarm recovery (DOSETAP-133).
- For an eligible future wake, persist the exact alarm intent before reversing the Dose 2 ledger entry. On restart keep it inactive until a complete read matches the original unresolved session and event set. A failed reversal, a different administration, an expired deadline or a newer reminder choice cannot restart that wake. Recovery never repeats the medication write (DOSETAP-133).
- Snooze replaces only wake-alarm roles. Still-future window-open/15-minute/5-minute safety reminders remain pending; reminders that have become stale are removed deterministically.

A reviewed Dose 1 commits a pending alarm handoff with its SQLite event. After interruption, reconciliation uses the saved interval or explicit No alarm for the unresolved active dose.

Completion, skip, opt-out, and later alarm changes supersede any older reconciliation suspended during pending-request inspection or repair.

The complete normative contract and failure table are in `docs/SSOT/alarm-scheduling.md`.

Code references:
- `ios/DoseTap/AlarmService.swift` (scheduling, cancellation, notification categories)
- `ios/DoseTap/Storage/SessionRepository.swift` (`sessionNotificationIdentifiers`, `cancelPendingNotifications()`)

### Critical Alerts Entitlement

The app supports the `com.apple.developer.usernotifications.critical-alerts` entitlement for time-sensitive dose reminders that must bypass Do Not Disturb and Silent Mode.

- Capability gating: `AlarmService.canUseCriticalAlerts` checks both `UserSettingsManager.criticalAlertsEnabled` AND the `CriticalAlertsCapabilityEnabled` Info.plist flag. If either is false, notifications fall back to `.timeSensitive` interruption level.
- Entitlements files (`DoseTap.Cloud.entitlements`, `DoseTap.Local.entitlements`): add the `com.apple.developer.usernotifications.critical-alerts` key only after Apple approves the entitlement request.
- 5-minute final warning (`dosetap_window_5min`) and wake alarms use `.critical` interruption level when `canUseCriticalAlerts` is true.
- All other notifications use `.timeSensitive` interruption level.

### Notification Permission Recovery

If the user enables notifications in Settings but iOS authorization is `.denied`:
1. `SettingsView` detects the mismatch via `validateNotificationAuthorization()`.
2. Resets `settings.notificationsEnabled = false`.
3. Shows an alert explaining the issue with a button to open iOS Settings (`UIApplication.openSettingsURLString`).

If authorization is `.notDetermined`:
1. Requests permission via `AlarmService.requestPermission()`.
2. If denied, resets preference and shows alert.

Code references:
- `ios/DoseTap/SettingsActions.swift` (`validateNotificationAuthorization()`, `openSystemNotificationSettings()`)

---

An in-window review that switches to a previously taken early dose preserves the selected occurrence and optional wake response. Switching screens never saves a medication event or starts the required three-second hold. Cancellation retires the review.

## Channel Parity (Dose Entry Surfaces)

All dose entry channels MUST use the same policy, transactional persistence, notification, diagnostics, and feedback boundary for the same action. This is a patient-safety invariant.

Entry surfaces:
1. **Tonight UI**: `CompactDoseButton` and `SessionSupportViews`
2. **Deep link**: `URLRouter`, for example `dosetap://dose1` and `dosetap://dose2`
3. **Hardware button**: `FlicButtonService`
4. **Apple Watch** (device candidate, DOSETAP-115): `WatchCommandRouter` -> `DoseActionCoordinator` (`surface: .watch`); live-only, now-only, two-step confirmation; early/extra/outside-window overrides are never sent from the watch. See [Watch companion contract](contracts/watch-companion.md).
   Watch reviews bind to the presented night and medication state. A new snapshot revision alone cannot invalidate or retarget consent. After an uncertain delivery, refresh receipts only. Never automatically repeat a medication command (DOSETAP-133).

`DoseActionCoordinator` is the single action entry point. It applies `DoseRegistrationPolicy`, commits through `SessionRepository`, records outcome-accurate diagnostics, and then performs the applicable notification work. A committed medication event with a failed notification side effect returns `attentionRequired`; a persistence failure returns retry guidance and must not publish success.

Required outcomes:

| Action | Required committed state | Notification outcome | Confirmation boundary |
| --- | --- | --- | --- |
| Record Dose 1 | Dose 1 event and active-session projection agree | Schedule the absolute wake alarm and window reminders; surface any scheduling failure after preserving the committed Dose 1 | Policy must allow the first dose; explicit reviewed occurrence and reminder confirmation required |
| Take Dose 2 | Dose 2 event and active-session projection agree | Cancel the applicable wake and window notifications after commit | Early, late, after-skip, and extra-dose paths require the matching explicit confirmation |
| Skip Dose 2 | Durable skip outcome for the active session | Cancel the applicable wake and window notifications after commit | Block before the window opens |
| Extra dose | New event with index 3 or greater; do not replace Dose 2 | Do not alter Dose 2 projection | Require explicit extra-dose confirmation |
| Snooze | Durable snooze count and intent remain consistent | Replace only the wake-alarm role group and retain future safety reminders | Allow only in the policy-approved active phase |

Code references:
- `ios/DoseTap/Views/CompactDoseButton.swift`
- `ios/DoseTap/Views/SessionSupportViews.swift`
- `ios/DoseTap/URLRouter.swift`
- `ios/DoseTap/FlicButtonService.swift`
- `ios/DoseTap/Watch/WatchCommandRouter.swift`
- `ios/DoseTap/DoseActionCoordinator+Watch.swift`
- `ios/DoseTap/DoseActionCoordinator.swift`

---

## WHOOP Integration

### Feature Flag

`WHOOPService.isAvailableInBuild` is `true` in `DEBUG` builds and `false` in Release builds until a reviewed server-side token broker replaces mobile client-secret handling (DOSETAP-12, DOSETAP-121). `WHOOPService.isEnabled` returns `false` in Release and reads `UserDefaults("whoop_enabled")` in `DEBUG`.

State transitions (Debug builds):
- **On connect:** `authorize()` sets `UserDefaults("whoop_enabled") = true` after successful OAuth token exchange.
- **On disconnect:** `disconnect()` sets `UserDefaults("whoop_enabled") = false` and clears Keychain tokens.
- **Migration (init):** If tokens exist in Keychain but `whoop_enabled` is `false`, auto-sets to `true`.

### OAuth and Token Refresh

- OAuth runs through `ASWebAuthenticationSession` with PKCE.
- Generated OAuth `state` values are 8-character URL-safe strings to match WHOOP's documented constraint.
- Required scopes are `offline`, `read:recovery`, `read:sleep`, `read:cycles`, and `read:profile`.
- Access-token refresh requests are serialized through one in-flight refresh task. This avoids racing WHOOP's rotating refresh tokens when multiple views fetch data after token expiry.
- Refresh requests include `scope=offline`.
- On API `401`, the app attempts one serialized refresh before disconnecting.
- Current iOS code still needs `SecureConfig.shared.whoopClientSecret` for WHOOP token exchange. Production builds must provide it through a secure server-side token broker or another secure injection path. Do not ship a plaintext client secret in source or logs.

### Data Surface Gating

All WHOOP data display is gated behind `WHOOPService.isAvailableInBuild`, `WHOOPService.isEnabled`, and/or loaded data presence checks:
- **Release builds (`!WHOOPService.isAvailableInBuild`):** Settings, Setup, About/Privacy, Dashboard Overview/Trends/Additional Measures/Data Review, Night Review, Nearby transfer disclosure, and Physician Report coverage omit unsupported WHOOP connection prompts when no WHOOP data is loaded. Imported historical Studio evidence and Debug provider scope remain preserved.
- **Debug builds:** WHOOP measurements appear with recorded WHOOP nights; otherwise Dashboard cards explain missing data and connection/range checks. Recovery and HRV appear in detailed WHOOP and recorded-summary cards with observed sample counts, all using the same provider aggregates.
- **Timeline:** `extractBiometricData()` returns empty arrays when `!WHOOPService.isEnabled`.
- **Night Review:** `HealthDataCard` hides the empty WHOOP section in Release and guards live fetches behind `WHOOPService.isEnabled`.

Code references:
- `ios/DoseTap/WHOOPService.swift` (`isEnabled`, `authorize()`, `disconnect()`)
- `ios/DoseTap/WHOOPSettingsView.swift` (connect/disconnect UI and configuration gate)
- `ios/DoseTap/UserSettingsManager.swift` (`whoopEnabled`)
- `ios/DoseTap/Views/Dashboard/DashboardViews.swift` (all WHOOP-gated sections)
- `ios/DoseTap/SleepTimelineOverlays.swift` (`extractBiometricData()`)

### Sleep Plan Display

`SleepPlanSummaryCard` displays "If in bed now" as hours+minutes (e.g. "8h 20m"), not raw minutes.

Calculation: `expectedSleepMinutes = wakeBy - now - sleepLatencyMinutes` (always ≥ 0).

Code references:
- `ios/Core/SleepPlan.swift` (`expectedSleepIfInBedNow`)
- `ios/DoseTap/Views/SleepPlanCards.swift` (`formatSleepDuration`)

## Work and wake advisories

Work status is separate from medication timing and resolution. Legacy Typical Week `enabled` values never imply working. Users explicitly choose a recurring work pattern and one advisory target: a fixed local cutoff, required wake minus a user-set buffer, or the existing Dose 2 target. No mode changes the medication window. Unknown work status produces no assumed work warning.

Resolve the wake date in the saved work schedule timezone from the canonical treatment-night date plus one calendar day, not from the current clock's date. Dated overrides take precedence over the recurring pattern. A one-day nonworking override suppresses only the work warning and commits no medication event. Dated wake edits leave the recurring pattern unchanged. DST gaps use the next valid local time and repeated times use the first occurrence.

Inside the medication window, passing the selected target on a working wake date shows the advisory in Confirm Dose 2. Adjust this date reveals I’m Not Working [exact date] and Change Wake Time. The explicit recording action revalidates the selected occurrence, timing and current schedule revision and commits only the applicable acknowledgement in dose metadata. Schedule changes never create a dose. A failed schedule write leaves the previous schedule and warning effective. After the medication window, only the retrospective resolution policy applies.

Work schedule configuration and dated overrides are stored together in SQLite `work_wake_schedule`. Weekly confirmation is an independent reminder and is deferred; its absence never blocks medication recording. Historical acknowledgements retain the schedule revision, timezone, wake instant, target instant and selected mode.

### Timeline Review metrics (DOSETAP-64)

- Review and its capture use the same read-only presentation of actual dose timestamps. MedicationTiming classifies the unrounded elapsed seconds; a displayed duration cannot determine the status. Early, In-window, Late and Invalid pair remain distinct. Capture materializes a standalone bitmap and rejects empty pixel output before opening the preview.
- An explicit skip shows Skipped. Dose 1 without Dose 2 shows Pending through the inclusive upper boundary, then Not recorded. No doses and an orphan Dose 2 are separate states. Contradictory taken/skipped records require review rather than a timing classification.
- Bathroom logs and disruption logs are counts of saved events, not durations or proof of every awakening. Zero logs means none logged, not zero awake minutes. Review does not estimate WASO from bathroom counts; Apple Health sleep information remains available in the existing timeline and provider cards.
- The summary describes recorded timing and missing information. It does not suggest moving doses or putting lights-out inside the Dose 2 window. Lights-out to final wake is labeled as logged elapsed time, not measured sleep; reversed or missing markers are unavailable.

### History bathroom-log summary (DOSETAP-65)

- History and the shared review-summary trend card show Bathroom Logs as a total count, not average awake minutes. Match the canonical bathroom event type; other quick logs do not contribute. Existing Apple Health awake intervals and their exports remain unchanged.
- Show the number of recorded nights with bathroom logs out of all nights included in the card. Nights without bathroom entries remain part of that denominator. Zero entries means none logged, not no awakenings or zero awake duration. An empty history shows No history rather than a measured zero.
- The card covers up to 14 most recent recorded night keys, not necessarily 14 consecutive calendar nights. Its header says Recorded nights and shows the actual count. Display the bathroom count explanation in compact History as well as detailed review/capture, with full accessible labels.
- Corrections and deletions refresh the same read-only summary. No migration, source-event rewriting, medication action or alarm change is part of this correction.

### Dashboard dose-pattern evidence (DOSETAP-45)

The [dose-pattern contract](contracts/dashboard-dose-patterns.md) separates reported administrations, explicitly completed counts, historical patient-reported plans and metric availability. It does not change medication records or alarms.

### Dashboard analytics contract (DOSETAP-45)

Calendar reporting windows follow the [shared range contract](contracts/dashboard-calendar-ranges.md).

- Food/outcome reporting parity: one versioned `collectedNight` projection exposes last-food finish/type/high-fat/notes, exact non-negative food-to-dose intervals, explicit Dose 2 wake/backup-alarm/following-day/final-wake answers, personal 0–10 sleepiness and assessment/record timestamps, and measured post-Dose-2 sleep with source/coverage. Raw questionnaire answers and revision history remain in the bundle; legacy 1–5 ratings and late-meal answers stay separate.
- Food analytics use completed pre-sleep logs only. High-fat Yes/No/Unsure groups and unrecorded nights remain distinct, use medians with per-outcome usable counts, and follow the selected range/provider. No dose changes, inferred fasting, causal claims or food-effectiveness score. Food notes remain a detail field rather than an aggregate.
- Manual and scheduled local exports share the Studio bundle writer and include all local questionnaire submissions, events, medication and inventory rows, plus a flat collected-night CSV. Scheduled exports do not fetch network/provider enrichment; source unavailability stays explicit. Publish a unique completed archive only after all files succeed; cancellation/failure must not advance the successful-export date. Scheduled timing and signed-device background behavior remain OS-controlled acceptance gates.
- The strict archive validator accepts omitted provider consent only for an explicitly local schema-2 export with a sessions array: `exportWarnings` must be a string array containing the exact element `Local snapshot only; provider enrichment was not fetched.` and structured provider payloads, availability, provenance, collected-night measurements and provider CSV values must not contradict that declaration. Explicit malformed consent remains invalid; other exports require the consent object with five boolean provider-state fields. An absent local consent object means not captured, not disabled or denied. This exception does not relax required metadata, questionnaire payload or ZIP validation (DOSETAP-13 / DC-12).
- Studio imports the versioned projection and shows/report-exports its fields without converting old ratings or inferring legacy wake answers. Missing projections in older bundles are unavailable, not zero. CSV quoting must preserve commas, quotes, CR/LF; spreadsheet-safe text escaping must round-trip through Studio. Export remains an analysis archive, not a content-equal whole-project restore guarantee.
- Studio export actions and metadata adapt to the available window width. Save status remains below the actions. Source iPhone build identifies the imported archive, not the running Studio app or the current phone installation. Redaction applies to generated reports; an imported bundle copy preserves the original data.

- Fixed-day ranges include exactly the selected number of civil night keys; 6M and 1Y use six/twelve Gregorian calendar months through the current evening-anchored night; malformed and future keys are excluded. All Time includes all discovered local history. Provider fetch horizons remain explicit: the separate read-only Apple Health dashboard query covers the selected and preceding periods plus two boundary days, capped at 730 days; WHOOP remains capped at 30 days. The dosing baseline is unchanged.
- Recorded dose events own retrospective timing; never infer Dose 1 from Dose 2 or an extra dose. Pending Dose 2 (before the existing upper timing boundary) is separate from missing outcomes. Recorded outcomes include explicit skips; on-time percentages use valid timestamp pairs only, with exact elapsed seconds and the shared MedicationTiming classification.
- Missing observations remain missing, never zero or an implicit negative answer. Bathroom analytics count logs; duration is not measured. Pre-sleep completion requires a completed log. Stress-driver frequency counts each driver at most once per night.
- Studio's 30-day dose-timing cards use valid recorded timestamp pairs only, disclose their usable pair count, and show No data when no pairs exist. Classify each pair from unrounded elapsed seconds, never a legacy adherence flag. The average interval is descriptive; it is not labeled Optimal, Good, or an effectiveness result.
- Sleep comparisons use one explicitly selected provider without fallback. Show sample counts, source coverage and fetch errors. Descriptive timing groups and associations do not measure medication effectiveness or establish causation; changes in an average are not automatically improvements.
- Dashboard defaults to a chart-focused Overview: full-period dose spacing, a sleep-versus-spacing comparison with confirmed single-dose categories, confirmed work-before-sleep symbols/filter and direct routes to records and analysis. Detailed summaries remain in Explore; Trends and Records retain their existing scopes. Empty, loading and partial-provider states remain visible. Existing Typical Week, nightly overrides, medication supply and alarm behavior are unchanged.

Tonight’s weekly summary covers the seven finished civil nights before the current night. “Dose 2 recorded” is the fraction of Dose-1 nights with a recorded second dose; explicit skips and unrecorded outcomes are shown separately. Gaps are not a day streak, and orphan second doses cannot inflate the rate.

Dashboard WHOOP sleep totals/stage proportions require all three sleep-stage fields; omitted stage, awake or disturbance fields are unavailable rather than zero. A recovery-enrichment failure preserves scored sleep data and surfaces a warning. This changes missingness presentation, not provider records.


### Dashboard build-14 metric parity (DOSETAP-45)
- Restore the useful build-14 summaries in every applicable section, using the same dashboard model: selected-range night count, finished-night in-window streak, category coverage, summary WHOOP recovery/HRV, nightly status, per-night coverage and descriptive interval change.
- The finished-night streak ends on the civil night before the current 18:00 night key, stops at a missing/non-in-window night, and is limited to the selected range. An active night never breaks or inflates it.
- Coverage is a count out of four existing record categories, never statistical confidence. Missing fields stay visible as unavailable; unknown observations never become zero.
- Colors identify timing (blue), sleep/check-ins (purple) and coverage (teal). Orange identifies record-review actions; provider recovery ranges and chart series retain explicit text legends. Directional comparison colors never imply that shorter intervals or higher values are better.

### Read-only dose/sleep durations (DOSETAP-57)

The optional Wake & Next Day Apple Health coverage check derives four durations from the same freshly checked local snapshot and reviewed provider projection: Dose 1 to initial sleep, awakening to Dose 2, Dose 2 to return to sleep, and the whole Dose 2 awakening. The contract is [reviewed dose/sleep metrics](contracts/reviewed-dose-sleep-metrics.md). These estimates do not record medication, infer skipped doses, replace dashboard totals, persist provider history, or supply awakening counts. Signed-device/provider, VoiceOver and release acceptance remain separate.

Timeline Review exposes a read-only dose/sleep check for its selected treatment night. It uses the existing saved reviewed window and repository loader, shows the associated Dose 2 awakening and source samples, and clears results after local changes, a night switch, backgrounding or Health preference changes. It does not replace the legacy stage chart or infer wake causes. See the reviewed-dose-sleep contract.

### Saved medication setup (DOSETAP-74, build 70)

Settings → Saved medication presets creates and revises patient-entered oral-solid
label information, with explicit review, immutable history and checked retry.
It never records medication as taken. Retention is displayed before entry.
See [MedicationPresets](contracts/MedicationPresets.md) for its full contract.

### Confirmed preset capture (DOSETAP-74, build 72)

Saved medication presets → Log taken reviews actual units and requires an explicit
Now/Earlier/Approximate/Unknown time choice. Prior saved-preset records are shown
separately from legacy picker records. Successful writes show a persistent receipt;
failed writes retain the same command for retry. Taken records preserve immutable
amount/time snapshots across restart. This does not enable medication estimates,
new alarms, automatic administration or audited Edit/Undo.

### Independent medication history (DOSETAP-74, build 75)

History → Medication history reads quick-log and saved-preset administrations
across all dates, including no-session and unknown-time records. It distinguishes
source, occurrence, explicit preset recording time and quick-log stored creation
time (which may be import time), and links the export meaning to Medication
Log / Confirmed Medications sheets and ZIP insights_bundle.json. Read errors are
visible, not empty success. No records are copied into nighttime dose history.

### Separate cloud dashboard reporting foundation (DOSETAP-76)

[Cloud dashboard reporting](contracts/CloudDashboardReporting.md) defines a
one-way private reporting feed for a separate iPad app. The core snapshot validator
and in-memory acceptance reducer reject incomplete, stale, corrupt or wrong-context
refreshes. The subsequent nearby slice adds a separate iPad target, protected report cache
and explicit foreground pairing. Clinical cloud uploads remain disabled. See
[nearby iPad delivery](../review/2026-09-26-nearby-ipad-dashboard.md) for validation
and acceptance gates. Phone records and alarms remain phone-owned.

Dashboard review contracts: [color and Night Mode semantics](contracts/dashboard-colors.md),
[positive recorded-dose spacing](contracts/dashboard-dose-eligibility.md), and
[explicit diary outcome matching](contracts/dashboard-diary-analysis.md). The
separate iPad may display validated timed sleepiness and reported final wake from
the same snapshot generation, with independent metric eligibility and exclusions.
Elapsed from Dose 2 to reported final wake is not measured sleep. See the
[full collection/comparison inventory](../review/2026-09-26-dashboard-data-comparison-inventory.md)
for implemented visibility versus remaining provider and context comparisons.

Cloud dashboard transport correction (DOSETAP-76): clinical CloudKit publishing
remains disabled because Apple5.1.3(ii) restricts personal health information in
iCloud. The owner selected investigation of both a private-server feed and direct
nearby device transfer. The reporting validator remains transport-independent; an
explicit not-collected amendment section cannot be mistaken for zero amendments.
### Calendar dashboard ranges and measurement coverage (DOSETAP-45)

The iPhone and separate iPad dashboard share the calendar reporting-window contract.
6M and 1Y mean six/twelve calendar months ending after the last treatment date,
with an adjacent preceding calendar period. Fixed 7/14/30/90-day ranges remain
civil-day counts. Show the exact dates and retain the 18:00 treatment-night anchor;
iPad evaluates the frozen report capture, while the phone freezes its refresh instant.
Apple Health queries derive their day count from both calendar periods plus two
boundary days, capped at 730. Display the actual requested query interval/as-of time
and whether the cap omits the beginning of the preceding period. Query coverage is
not proof of measured data completeness. All Time retains local history without
promising unlimited provider history. Range changes refresh provider data. WHOOP
remains a 30-day query with explicit disclosure.
Coverage shows available and missing selected-provider sleep readings, explicitly
answered following-day type, final wake and timed0–10 sleepiness. Unreadable diary
records do not count as answers; zero sleepiness with a valid nonfuture timestamp
is usable. Counts describe recorded nights, not all calendar days or clinical
confidence. Missing stays missing. Shipping records are local; staging CloudKit
is not a promise of iPad synchronization.

### Dashboard provider access (DOSETAP-45)

Dashboard provider access changes follow the [invalidation contract](contracts/dashboard-provider-access.md).
An integration preference change, known access loss, WHOOP disconnect or account
change invalidates pending dashboard provider results and removes affected in-memory
summaries. Local diary/dose records and the other provider remain separate. Re-enabling
an integration requires a new query; an older request cannot republish after an off/on
cycle. This does not detect HealthKit read revocation that Apple exposes as an empty
query, add a persistent provider cache, or retain data after transient errors.

### Nearby Apple Health evidence (DOSETAP-76)

Optional bounded sleep-source transfer and receiver validation follow the
[provider evidence contract](contracts/dashboard-provider-evidence.md). This adds
original provider intervals, not reviewed sleep totals or dose advice.

### Dashboard session identity (DOSETAP-45)

Dashboard rows retain exact session identity independently of treatment-date grouping. Same-date sessions never share dose pairs, questionnaires, events or outcome answers. Date-only legacy records remain a labeled unresolved row and cannot supply a paired interval. The reporting read is one SQLite snapshot; failed or partial reads preserve the previous dashboard and report failure. Provider episodes keep a separate stable source identity. A treatment date alone cannot associate provider sleep with medication. Explicit saved provider associations take precedence. Without any saved relationship for the episode or the session/provider, a transient time-supported association may attach the selected primary episode to the sole resolved treatment-date session: exactly one Dose 1 lies from 120 minutes before to 30 minutes after the observed episode start, every additional canonical dose lies before its observed end, and the observed span is positive and at most 16 hours. Duplicate/conflicting doses, multiple local sessions, nonfinite or missing bounds and stale explicit relationships stay separate. This is labeled automatic time matching, not a reviewed relationship, and creates no stored association. Date alone never suffices. Apple Health still returns the selected primary episode per evening; this does not claim complete episode discovery. Session closure is lifecycle evidence, never administration-count confirmation.

Explicit dashboard sleep matching saves a local-only versioned relationship between a named provider episode and a resolved session. Saving requires a fresh current provider snapshot and unchanged local records. The saved provider and complete local-source fingerprints must still match before sleep attaches; corrected records/episodes return to provider-only review without deleting sleep. One provider episode cannot belong to two sessions, and one session cannot silently replace an already matched episode from that provider. Removing a match changes no dose or provider record. Association metadata is excluded from nearby/cloud transport until provider transport consent is implemented.

Provider-match confirmation captures immutable local/provider fingerprints and the displayed relationship revision (including explicit absence). A later source, session or relationship change rejects the confirmation. Unlink likewise requires the reviewed revision. Saved relationships remain removable when current provider evidence is missing or changed. A failed/cancelled local refresh blocks new matching until a complete publication succeeds. Dashboard pending-dose status requires the actual unended current-session lifecycle; an unclosed historical record is not active.
## Independent daytime diary (DOSETAP-58)

[Daytime contract](contracts/daytime-check-in.md) defines separate custom 0–10 observations, revision history and failure semantics. They do not create or close nighttime sessions and are not licensed scale assessments.

Optional daytime reminders use the [versioned prompt contract](contracts/daytime-prompts.md): explicit opt-in, a seven-day routine horizon, quiet/sleep suppression, independent actual assessment time, and no inferred delivery or symptoms.

### Dashboard context annotations (B24)

Relevant trend comparisons partition by the explicit patient-entered medication-label revision period and recorded questionnaire instrument/content version/language. Label references are not verified prescriptions or proof of administration. Effective dates come only from source effective intervals; recording a questionnaire version does not establish its rollout date. Unknown occurrence/effective dates remain unplaced with their recorded observation provenance. Unknown context or an observation spanning a context boundary remains separate rather than silently joining a compatible stratum. Missing doses and current preferences never manufacture historical regimen changes.

The native dashboard reads context, exact sessions, provider relationships and the immutable preset ledger in one transaction. Stored normalized questionnaire versions join only the matching source record, exact session ID and treatment date. Orphan/mislinked content evidence remains in the annotation ledger; legacy responses without a version keep an unknown version. Context uses actual dose/provider bounds, never form completion or the treatment-date label. `contextReadReady` is false during refresh, after read failure or provider invalidation; report/filter consumers require it before using the retained timeline.

### Sleep and naps review (DOSETAP-45)

[Sleep and naps contract](contracts/sleep-naps.md) defines independent reviewed nap episodes, explicit daily completeness, overlap reconciliation and separate reported/rest/provider measures.

### Nearby matched Apple Health episodes

The optional `sleepEpisodes` sidecar carries named Apple Health main-episode derivations from the already opted-in bounded raw sleep packet, including original query completion time. It never performs a new query or enables sharing. Local association is exported only after the current saved provider and local fingerprints match within the raw-row SQLite snapshot transaction. Missing, stale or ambiguous matches retain provider-only identity. Private fingerprints are never transported. Episode intervals and original endpoint definitions remain distinct from app closing/check-in times. The consumer validates bounds, source receipt and exact local identity; an absent sidecar is unavailable, not zero sleep.
Context and morning outcome comparisons follow [the context contract](contracts/context-morning-outcomes.md).

### Shared dashboard inspection

[Shared inspection contract](contracts/dashboard-inspection.md) defines canonical selection, applicable filters, failed-read behavior, frozen work-context classification and atomic prospective work-plan capture. Night-level filters do not silently become independent daytime filters.

### Independent roadmap records in explicit exports

Studio bundle schema 6 retains original typed SQLite rows for daytime check-ins/events, nap history, prompt schedules, physician review history, work context and dashboard review/association metadata in a required root `independentSourceRecords` array. These records retain their own identifiers and revision payloads without invented night/date associations. All source reads must succeed before publication; an empty array means no records, not a failed read. Studio preserves the rows through import/re-export and exposes their fields in the workbook source catalog. This explicit local archive contract does not expand nearby provider-sharing consent. Older schema 1–5 archives remain readable.

Independent payload strings are preserved byte-for-byte as SQLite text. Daytime assessment/event payload timestamps use seconds since 1970; prompt payload timestamps use UTC ISO8601 with millisecond precision; nap, physician-review, work-context and dose-review Codable payload timestamps use seconds since 2001. The workbook Field Guide identifies this difference; source numbers are not silently converted between epochs.

Schema 6 declares `archiveScope=manual_full_local_records` and `independentRecordsIncluded=true`. Scheduled archives retain the schema 5 local subset, declare exclusions and direct users to the full manual export for independent records. Neither archive scope is a tested full-app restore.

Full manual Excel and Studio exports require an explicit review describing original private notes and exact timestamps before any file or provider enrichment is created. Cancel creates no archive. Scheduled exports retain the labeled local subset. Focused dashboard/physician exports preserve their separate selected-record policies; a full archive is deliberate raw-record disclosure, not a default clinical report or tested app restore.

### iPad independent daytime companion

The daytime companion reads immutable transferred custom observation/event revisions and nap source records. It uses an explicitly supplied civil half-open report period frozen at source capture, never treatment-night date matching. Unknown collection or work/medication context remains unknown. Scheduled, self-initiated, symptom-triggered and retrospective samples retain separate filters and comparable strata; sparse ordinal points never become a continuous curve or ESS score. Export contains only the selected points with their source revision, exact occurrence/recording times, definitions and filter scope.

### Phone dashboard recovery (DOSETAP-45)

The overview-first phone navigation follows [navigation](navigation.md). Build 89 owner-reported appearance and responsiveness are unresolved acceptance failures. Restore useful first-screen summaries and secondary detailed inspection without changing records, source eligibility or historical questionnaire confirmation. Validate normal and accessibility layouts and measure rendering/refresh work; reachability alone does not establish usability.

Dashboard reporting-window, period-row and replay projections are in-memory read caches only. Published model changes invalidate them synchronously after mutation; reviewed-coverage changes and provider-access revisions invalidate replay evidence. Cache hits preserve exact IDs, ordering, source eligibility, endpoint choices and export values. No cached projection writes records or survives process restart.

Dashboard refresh captures typed local rows, preset evidence and provider relationships in one synchronous read transaction, then closes the transaction before decoding the immutable copy off the main actor. The worker never receives SQLite handles, storage objects or shared mutable date formatters. Cancellation and local-record/provider revisions prevent obsolete publication. Existing synchronous snapshot consumers retain the same decoding and identity rules.

On first dashboard load with enabled providers, publish a complete local-only snapshot before awaiting provider requests. This provisional display keeps provider matching, dose-review and context readiness false until final refresh publication. Existing displays remain retained during subsequent refreshes. A local read error is visible and never replaced by an empty success; cancelled or superseded work cannot overwrite a newer display.

### Dashboard timing presentation (DOSETAP-45, build 92)

Build 92 supersedes the build-91 two-count/14-pair overview with the full selected-period interval scatter requested by the owner. Timing colors and the existing inclusive 150–240 minute reference are separate from work-before-sleep marker shapes. The second view plots recorded main-sleep minutes against spacing, with confirmed single-dose nights at a separately labeled Single dose category at zero; their actual interval remains not applicable. Missing Dose 2 alone is not confirmation. Existing morning skip and later dose-time corrections drive classification without duplicate chart entry. Shared filters apply to the overview comparison. Exact records and source details remain expandable. See [the replay contract](contracts/dashboard-replay.md) and [build-92 evidence](../review/2026-10-01-dashboard-timing.md).

The bounded Overview uses an eager vertical stack so returning from Records and scrolling does not recycle its chart/cards through a lazy layout. Larger record/analysis collections retain their own existing layouts.

Dashboard navigation and control backgrounds explicitly follow the selected Light, Dark or Night appearance so a theme switch cannot leave a contrasting stale header band.

### Sleep interval chart inspection

Overview Sleep vs spacing and Trends Interval vs Sleep share exact canonical observation rows. Confirmed single-dose nights with recorded sleep appear at a labeled zero category, never as measured zero-minute spacing; unknown dose count and missing sleep remain unplotted. Single-dose markers use a distinct teal color and a 1 label with sleep minutes; larger outlined markers retain blue/lavender/amber spacing colors (warm variants in Night Mode); confirmed work/off/unknown use square/circle/diamond shapes independently. Grid lines show 25-minute divisions and finer 12.5-minute interval subdivisions, with adaptive labels and bounded tick counts. Tap or pointer hover inspects exact source values; overlapping targets offer all candidate identities. Pinch and accessible zoom controls change only display scales, focus around selection and retain a reset. Changing provider, range or source rows resets display zoom; it does not edit records, filters or exports.

Phone94 introduced chart inspection; phone95 additionally projects saved morning night context. Installation and physical acceptance require separate evidence.

### Morning-reported night context in timing charts
Timing charts default to the saved morning check-in's night type for the exact resolved session and treatment date, not its morning submission date. Off, work, into block, out of block, recovery and unsure remain distinct; first-night-off is an independent positive report. Invalid, future, ambiguous or mismatched check-ins remain unknown. Reviewed adjacent-shift attendance is available as a separate basis and must never be inferred or written from a morning category. Point details and CSV preserve the morning record identity and reported timestamp alongside the existing reviewed work classification.

Sleep-spacing inspection keeps a display-only viewport separate from record selection. Zoom initially focuses a selected night, then preserves the viewport; dragging a zoomed plot or accessible directional controls moves the viewport within full data bounds. Selecting another night does not jump the viewport. Reset and source/filter changes restore the full range. Nearby plotted records open a dated candidate chooser, preserving their exact identities and values; shared coordinates do not establish duplicate storage rows. Neither viewport nor inspection selection changes source data or export coordinates.
