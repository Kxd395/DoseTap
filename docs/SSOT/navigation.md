# DoseTap SSOT Navigation

Status: Current SSOT index
Last verified: 2026-09-30

This file is a pointer map for the SSOT. The canonical spec lives in `docs/SSOT/README.md`.

Morning Check-In keeps one Complete Check-In action in the bottom safe area while
answers scroll. History retains Review History Answers and its separate explicit
confirmation. The keyboard must leave the action visible. Cancel never submits.
The section menu jumps directly to Dose review for current check-ins, including
when an unlogged dose puts the review at the top. The menu also reaches Sleep
quality, Day/night context, Morning functioning, Symptoms and Notes. History answers
omit the Dose review shortcut. Accessibility sizes use a scrollable list of links
in place of a compact menu. The pinned reminder at these sizes uses
short text and the full explanation stays in the form and VoiceOver label.

On iPhone, Tonight places the Pre-Sleep Check entry immediately before the primary dose action, including its logged/edit state. Preparation precedes taking a dose; quick logs and statistics follow the nightly actions. Log Medication and Daytime check-in are not nightly dose actions; they appear last, under Other records, after the quick log and summaries (DOSETAP-90). When the Dose 2 alarm cannot be confirmed, Tonight shows a full-width warning with Retry Alarm instead of a caption. Optional bottle-opening recording remains available in Pre-Sleep Check. Tonight's Bottle & supply card exposes amount and unopened-stock status plus direct quantity setup/review; it does not record an opening or dose merely by being opened. All five tabs share a native toolbar with theme at the leading edge and current-page capture at the trailing edge. Timeline exposes capture in both Live and Review, even without records. Its separate review-summary capture stays within Review content. Global floating controls must not cover screen content or back navigation. The work-warning sheet separates its dated schedule summary, explicit recording action, and date-only adjustments.

Take Dose 1 presents a native review sheet with occurrence, reminder presets and
an exact alarm preview. Confirmation stays in the bottom safe area while content
scrolls. The saved result separates medication from alarm verification and permits
alarm-only retry/change. An active/unlocked Dose 1 deep link opens this review;
Flic directs the user to review in the app. Neither external action records a dose.

## Quick Links

**Weekly work context (DOSETAP-135).** Settings > Weekly Schedule > Set working days enables a recurring week. Use in Morning Check-In is a separate opt-in. A workday is the wake date on which the shift starts. Shift hours may cross midnight. The weekly editor previews the first shift after time off, subsequent shifts, the first day or night off and later time off. Turning off transitions reduces these to Work Day/Night and Off Day/Night. With no working days selected, an explicitly enabled week means off every day. With work tracking disabled there is no suggested answer.

The morning draft uses the treatment date plus one calendar day in the saved schedule time zone. A date-specific exception takes priority on either side of a block boundary. The current clock, submission date, required wake toggle and 6 PM rollover do not choose the workday. A manual plan for a single check-in affects only that draft. The existing check-in Save commits it. Cancel leaves the saved week and check-in alone.

A new morning and the verified current missed check-in can show the saved plan. The older incomplete-session banner starts with an empty work answer. Editing an existing record reads its snapshot. Filling a blank past morning in History starts without a schedule. The check-in stores planned context separately from reported night type, confirmed work shifts and safety answers. Weekly planning cannot mark attendance, record or change a dose, set an alarm, or link a Dashboard work roster. Existing work warning preferences remain in effect. The separate work timing warnings control appears for known workdays or dated exceptions. It starts off for a new schedule without exceptions. At accessibility text sizes the calendar opens a scrollable list of all seven days.

The nightly alarm indicator is labeled “Dose 2 alarm” to distinguish it from the morning “Wake by” time. Scheduling errors and retry remain visible; internal reconciliation metadata does not occupy the main nightly flow.

Weekly Schedule in Settings owns one draft and explicit Save for recurring wake times, workdays and warning preferences. Fill selected days is optional. Days refer to wake dates; disabled means no wake requirement. Tonight shows a compact effective “Wake by” summary above Pre-Sleep Check. The first Pre-Sleep Check card shows the plan and editable “Just for tonight” override after bottle recording. The nightly override does not change Typical Week. The override and displayed plan use the same pre-sleep display session key. After explicit consolidation, recurring wake preferences are owned by the SQLite work/wake document; SleepPlanStore reads this schedule and retains separate one-night planner overrides; the large planning and override cards are not duplicated on Tonight.

Nightly wake overrides persist in the existing local UserDefaults store under `sleepPlan.tonightOverrides.v1`, keyed by dosing-night date. They survive relaunch; obsolete entries are removed when the displayed dosing night changes. Clearing an override restores the Typical Week wake time, not the overridden time. These planning preferences never record a dose.

- Domain entities and invariants: `docs/SSOT/README.md` (Domain Entities and Invariants)
- Dose flow state machine: `docs/SSOT/README.md` (Dose Flow State Machine)
- Session rollover state machine: `docs/SSOT/README.md` (Session Rollover State Machine)
- Event flow diagram: `docs/SSOT/README.md` (Event Flow)
- Time boundary model: `docs/SSOT/README.md` (Time Boundary Model)
- Storage and persistence: `docs/SSOT/README.md` (Storage and Persistence Truth)
- HealthKit model: `docs/SSOT/README.md` (HealthKit Interaction Diagram)

## Key Source Files

- Dose button actions: `ios/DoseTap/Views/CompactDoseButton.swift`
- Tonight tab: `ios/DoseTap/Views/TonightView.swift`
- Quick log grid: `ios/DoseTap/Views/QuickEventViews.swift`
- Event logger: `ios/DoseTap/EventLogger.swift`
- Session repository: `ios/DoseTap/Storage/SessionRepository.swift`
- Storage core: `ios/DoseTap/Storage/EventStorage.swift` and `ios/DoseTap/Storage/EventStorage+*.swift`
- Dose storage: `ios/DoseTap/Storage/EventStorage+Dose.swift`
- Morning check-in storage: `ios/DoseTap/Storage/EventStorage+MorningCheckIn.swift`
- Check-in submissions: `ios/DoseTap/Storage/EventStorage+CheckInSubmissions.swift`
- Domain core: `ios/Core/DoseTapCore.swift`
- Window calculator: `ios/Core/DoseWindowState.swift`

## Related Canonical Docs

- Database schema: `docs/DATABASE_SCHEMA.md`
- Data dictionary: `docs/SSOT/contracts/DataDictionary.md`
- Diagnostic logging: `docs/DIAGNOSTIC_LOGGING.md`
- Session trace reading: `docs/HOW_TO_READ_A_SESSION_TRACE.md`

## Repository Index

- Project README: `README.md`
- Documentation lifecycle index: `docs/README.md`
- Architecture overview: `docs/architecture/README.md`
- Testing guide: `docs/TESTING_GUIDE.md`
- Feature triage: `docs/FEATURE_TRIAGE.md`
- Work tracking: `docs/PLANNING.md`
- Production readiness: `docs/PRODUCTION_READINESS_CHECKLIST.md`
- Archived point-in-time plans/results: `docs/archive/`

## Focused dashboard views

Dashboard opens on a chart-focused Overview with the full selected-period dose-spacing scatter, a Sleep vs spacing view including confirmed single-dose nights, work-before-sleep shapes/filter, and direct Records/Explore actions. Detailed dose, sleep and recovery summaries remain in Explore. Four short destinations organize the phone: Overview, Trends, Explore and Records. Explore retains all detailed replay, interval, sleep/nap, dose-pattern, work, context, daytime and physician routes, and the legacy recorded-measure panels. Short period/view controls use compact typography without clamping accessibility sizes; lengthy reporting, source and timezone explanations belong in expandable content or the shared-filter sheet. Detail pages retain a direct Overview route. The visible page title is separate from the short navigation control. The Overview timing comparison and detailed comparisons honor the shared night-inspection filters; recorded-measure trend cards describe the whole reporting period. Unsupported legacy questionnaire aggregates remain withheld.

Replay-related pages and the internal replay mode menu share one model-owned mode. Changing a page only changes presentation: it does not reload sources, reset the reporting period, clear a stable observation selection or invalidate checked sleep coverage. Actual source, selection, cutoff, timezone or provider changes still invalidate checked evidence. A refresh retains stable identifiers while marking filtered or unavailable selections explicitly.

The shared-filter sheet owns sleep source, dose pattern, work phase and planned/confirmed basis, documented context and partial-value inclusion. Resetting filters retains the selected night/provider ID; clearing that ID is a separate action and does not clear an independent nap or daytime selection. Each independent-record view states its own period and filter scope. Night-empty guidance cannot hide daytime, nap, medication or physician records.

Review Data retains source coverage, integrations, provider matching, duplicate review, the metric inventory, local/iPad storage explanation and the color/missing-data legend. Other Recorded Measures retains the trustworthy dose/provider panels and the selected panel when leaving and returning; these panels explicitly describe their whole-period scope. Original morning and pre-sleep questionnaire values remain inspectable with stable source identity and needs-review labels, without inferred confirmation, absence, percentages, averages or paired outcomes from legacy defaults. Provider errors and unavailable states remain visible, and refresh awaits completion.

## Saved medication setup (build 70)

Settings → Saved medication presets → Add medication preset or Revise preset.
Revision history is read-only. Save preset only writes label setup, never a taken
administration. Existing My Medications picker settings remain a separate route.

### Independent daytime diary

Tonight → Other records → Daytime check-in → Record now opens the existing current-observation
editor in one tap. The card stays available independently of nightly session
state. Review check-ins opens the same ledger as History → Daytime check-in.
Daytime reminder links on the card and ledger open the existing reminder settings;
schedule changes still require Save reminder. Successful saves show the recording
timestamp on Tonight without displaying a previous rating before another entry.

History → Daytime check-in opens independent observations, current custom 0–10 entry, explicit remembered entries and correction history. Opening does not create a nighttime session. No score is selected initially; save failure retains the exact pending revision for retry.

### Original diary records

History → Diary records lists every independent collection kept from build 108
onward: daytime check-ins and events, naps, reminder history, physician visits,
work context, dose reviews and provider associations. Opening a record shows its
stored fields and original payload without changing it. For daytime check-ins,
the latest revision offers Correct response, which opens the same editor as
History → Daytime check-in; earlier revisions stay in the list.

## Dashboard reporting period

The phone dashboard's reporting-period menu offers 7/28/90 days, 6/12 calendar months and legacy preset ranges. Custom dates opens one cancellable review sheet with inclusive start, exclusive end and captured timezone; Apply validates before changing the selection. Since last completed visit reads confirmed visit history and directs an empty-history user to Physician review without substituting a booking or a guessed date. The period explanation identifies whole treatment-night membership at the 18:00 rollover, including boundary-night overlap.

## Physician review

The physician-review screen opens a completed-visit history and explicit report-period selection, followed by unscored activity notes and questions. Save and preview persists one immutable snapshot. Saved previews reopen the captured values; corrections generate another preview. The preview contains a separate Share button. Opening or saving never invokes the activity sheet or sends health records.

### Optional daytime reminder

The reminder page opens with saved status, last-check time and the next future
verified queued attempt. The queue horizon and saved timezone remain explicit;
displayed status times use the device timezone. Permission denial offers Open
iOS Settings. Save is available in the toolbar as well as below the configuration.
The draft waits for a valid load, remains separate from saved status and survives
refresh without losing unsaved edits. Unreadable state disables edits and Save
until a valid retry.

Settings → Daytime reminder provides one explicit Save for the master opt-in, selected weekdays, anchor, saved timezone, quiet hours and independent off-day rule. Clock anchors use a chosen clock time; main-wake anchors use an elapsed-minute offset; work anchors require reviewed shift endpoints or a saved break. “Use current timezone” is an explicit action; travel does not silently replace the saved zone. Enabling requires at least one weekday. Pausing remains available with an empty draft selection and retains the previous valid day selection. Status shows scheduled-through and expandable reasons for unscheduled dates. History keeps original intended time, anchor label and actual assessment time separate. Notification taps open an unanswered current check-in with immutable schedule protocol identity and label.

## Bedtime exceptions (DOSETAP-128)

Early and expired-window reviews open directly from Tonight. Both keep the warning and already-taken confirmation together. The hold takes three seconds. An explicit missed action remains separate. Earlier tonight reveals the time controls. Work-date adjustments are secondary. Reasons and notes belong in the morning dose audit. No medication is recorded by navigation, alarm dismissal or choosing how the person woke.

## Dose controls and alarm screen (DOSETAP-90, DOSETAP-91, DOSETAP-93)

- The dose button's spoken label contains its visible text. Status is its accessibility value. Before and after the window, the same orange “Review Dose 2” button identifies Early or Late and reminds the person to log only a dose already taken. Tapping it opens the warning without recording anything.
- Snooze controls name the configured snooze length (1–30 minutes), not a fixed 10 minutes.
- The open-window status shows the alarm target and the window closing time. In the last 15 minutes, one countdown shows the closing time and minutes left in plain wording.
- The in-app alarm screen offers Record Dose 2…, Snooze and Stop Alarm. Record Dose 2… stops the sound and starts the same Record Dose 2 review as the Tonight button; nothing is recorded until the user confirms. Snooze uses the notification snooze policy. Stop Alarm leaves Dose 2 unrecorded. The alarm screen is presented from an observer of the alarm service, so it appears as soon as ringing starts. A Record Dose 2 request from the alarm screen is used once and expires after 10 seconds.
- Tonight shows every Quick Log button Settings allows (16). Labels use scalable text styles; accessibility text sizes use at most three columns.
- First-run setup shows only choices the app applies. Notification sound, auto-snooze and data-retention pickers were removed; setup states that records stay on the device until deleted in Settings.
- The Dashboard WHOOP card says WHOOP is not connected when there is no WHOOP connection, instead of asking for a wider date range.
