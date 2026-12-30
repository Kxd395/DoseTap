# Local bottle tracking

DOSETAP-77, owner-authorized 2026-09-28 extension to the earlier reminder-only scope.

This bounded slice records reported receipts and explicit bottle openings locally.
Enter a receipt count from 1 to 100 before confirmation. Receiving bottles
never records medication or automatically replaces an open bottle. Starting a
tracked bottle explicitly replaces the current bottle for display; it does not
claim the previous bottle was empty. Legacy timestamp-only openings remain intact
and are not assigned to a shipment by inference. Entries may represent only the
unopened portion of a delivery, not its total shipment count. Already-open unlinked
bottles do not receive stock-based notices; a direct calendar-reminder route is
available while explicit current-bottle adoption remains a follow-on.

The display separates tracked unopened bottles, the active opening date, and
recorded dosing nights since opening. A dosing night is a distinct stored treatment
date with canonical taken nighttime events in the opening-to-now interval. Skips,
snoozes and independent daytime medications do not count. Missing or conflicting
identity data is disclosed and excluded, and a failed read is unavailable, not zero.
This temporal count is not proof that a particular bottle supplied each dose.

When no tracked unopened bottles remain, show a last-tracked-bottle notice. On the
third recorded dosing night since that opening, emphasize the owner-requested
contact reminder. This is an in-app notice, not proof of pharmacy contact, approval,
ordering or shipping. Existing explicitly saved calendar notification stays
independent and available as a fallback. No medication alarm changes.

## Confirmed quantity and preparations (DOSETAP-77)

Quantity tracking is opt-in per bottle, including an existing unlinked opening.
An explicit XYWAV 0.5 g/mL baseline records the amount still IN the bottle, excluding
already-prepared doses. A full 180 mL bottle is nominally 90 g. Confirming **Start a full XYWAV bottle** creates the opening and its
90 g baseline atomically from the standard 180 mL product. Both retain the same
action ID in their separate ledgers; retries never refill the bottle or duplicate
the receipt withdrawal. Existing openings and photos never initialize a balance.
Each preparation requires an explicit choice of one or two equal doses, starts with a blank amount and shows the total before confirmation.
An opening requires a condition selection. A partial amount can remain unknown.
The previous bottle defaults to unknown. An estimated empty bottle opens the
same review form. These actions never record medication as taken.
Undoing an unused full-bottle opening voids its automatic baseline in the same
write. Later quantity actions must be corrected first; history remains retained.
The estimate is baseline minus confirmed preparations since that baseline. Grams
are stored as integer milligrams; dilution water is excluded. There is no default prescription.

Tonight always exposes quantity status and tracked unopened-bottle status. A
compact-layout supply card follows the primary dosing control so supply details
do not push that control out of the initial view at normal text size. The page
can scroll to fit supply and weekly information; larger text remains scrollable.
A confirmed balance displays grams.
an absent baseline displays "Amount remaining: not recorded" with a direct amount
setup/review route. Unknown stock remains "not recorded", not zero. Recorded nights
appear separately and never initialize or deduct a quantity. A checked read failure
is shown as unavailable, with retry guidance rather than a setup prompt.

Each preparation has its own ID, bottle ID, amount, mixing time and recorded-at.
The capture explicitly asks when the medication was mixed with water.
Preparing two doses explicitly creates two records in one durable write. A
preparation can be linked to an existing canonical taken-dose record, or explicitly
marked discarded. Neither action deducts bottle stock again. Supply actions never
create, correct or cancel medication events or medication alarms. Deleted/changed
linked dose evidence is flagged for review, not silently substituted. Dose-link
candidates and usage counts share the same checked date-group projection. A
legacy NULL, blank or date-only dose identity makes the entire date unresolved;
legacy event-name aliases participate in duplicate checks through the existing
canonical event vocabulary. One dose
cannot consume multiple preparations in this slice; split-bottle allocation remains
open. Prepared-but-unresolved is not proof of a skipped dose or available medication.

The quantity ledger preserves corrections by voiding the latest applicable action;
undoing a preparation is a correction of an erroneous entry, not returning mixed
medicine to the bottle. Dependent actions must be undone first. Reconciliation
baselines keep earlier evidence and require an explicit reason. Backdated changes
must not reorder inventory history. Failed writes preserve inputs and expose retry.

XYWAV diluted-dose instructions require use within 24 hours after mixing and
otherwise disposal. The UI shows the original preparation time and elapsed-limit
review state; it never recommends taking, auto-carries a dose into tomorrow, or
records disposal based on a timer. Reported historical use beyond the limit remains
recordable through the medication ledger and can be linked with a review warning.
Official source checked 2026-09-28:
https://dailymed.nlm.nih.gov/dailymed/drugInfo.cfm?setid=1e0ae43a-037f-42af-8e23-a0e51d75abe8

Missing withdrawals can overstate stock. A forecast requires confirmed stock and
an effective, user-entered plan. Future plans never fill an earlier gap. Existing
night-count contact notices stay independent; automatic quantity-triggered alerts
and pharmacy contact remain outside this slice.

Source truth remains one versioned SQLite supply document through
Views -> SessionRepository -> EventStorage. Commands preserve legacy records,
validate counts/identities/times, and publish success only after a durable write.
New fields are optional when reading older version-1 documents; the first tracking
receipt/opening command writes at least version 2 so older apps reject rather than erase the new records. Settings supply JSON and
Studio ZIP/Excel retain the source document and field-level evidence. This is not
a promise of full-app restore. No cloud or pharmacy integration.

Export retains exact source dates in optional `supplyStateJSON`, with
`supplyStateEncoding` equal to `json-date-seconds-since-2001-v1`. The outer bundle
still uses its existing timestamp convention. A conditional Bottle & Supply sheet
and Source Fields expose receipts, openings, reminder revisions and void history.
Inventory/manual snapshots remain separate. Invalid persisted supply fails the
export rather than silently omitting it.

Quantity commands write supply version 3 with optional `quantityEntries`; older readers reject rather than strip the ledger. No SQL migration or historical backfill. Studio ZIP, supply backup, Source Fields and Bottle & Supply retain every quantity entry and dose-link snapshot.

An amount entry does not establish unopened stock. If no receipt has ever been
recorded, the unopened count remains unknown even after the document upgrades to
version 3. All new-bottle entry points use the same full-bottle confirmation.
Without a receipt, an explicit full opening can initialize 90 g but stays
unlinked, with stock-based refill notices unavailable. Existing dated openings
never receive an automatic backfill. Quantity pages refresh after a saved change.

## Supply check, v4 corrections, and nights-left estimate (DOSETAP-102)

Version 4 extends the single SQLite `supply_state` JSON payload (no SQL migration)
while retaining lossless reading and export of versions 1–3 and rejecting version 5+.

- **Check my supply (`SupplyShelfCheck` & `SupplyDosePlanEntry`):** One screen records
  counted sealed bottles (or *Not sure*), the open bottle level (*Full*, *About ¾*, *½*,
  *¼*, *Exact g*, *Not sure*, or *None*), and an effective-dated Dose 1 / Dose 2 gram plan
  (Dose 2 may be none for single-dose schedules). Saving keeps prior history intact and
  never subtracts a sealed bottle for an already-open bottle or fabricates a delivery.
- **Unblocked openings, date corrections, and losses:** Opening a bottle is never disabled
  at zero sealed stock; the sheet asks whether a delivery arrived and can record both
  atomically. Undoing the only delivery returns unopened stock to *not recorded* rather than
  `0`. Same-day receipt/opening checks compare by calendar day. Any non-voided opening
  supports **Correct date** with retained correction history (`SupplyOpeningDateCorrection`),
  a 10-second quick **Undo** after saving, and a duplicate-opening check when the current
  bottle has more than 2 nights left. The saved row stays in place while the opening
  is current and the form stays open. After ten seconds, Undo opens the standard
  supply confirmation so the form never scrolls itself under a pending tap.
  **Report a loss** (`SupplyLossEntry`) covers damaged
  sealed bottles, bottle spills, and discarded mixed doses with chip reasons and voidable
  history.
- An opening-based estimate uses the current confirmed bottle balance, which already
  includes preparations. For each treatment night, deduct only use above the amount
  already prepared from that bottle. A linked preparation follows the reported dose
  night. An unlinked preparation counts against its preparation night for estimation
  only. Discarded preparations do not offset other use. A later balance confirmation
  starts a new calculation. No estimate changes inventory or medication records.
- **Conservative nights-left & call-by estimate (`SupplyEstimateEngine`):** Starts from the
  latest known anchor (shelf check or confirmed opening) and counts night by night: logged
  doses subtract their logged grams or active plan grams, explicit skips subtract `0`, and
  unlogged completed nights subtract the planned nightly amount so missing data errs early
  (D1). Losses subtract once. An open bottle marked *Not sure* adds `0` to call-by and labels
  the estimate **At least**. Anchors older than 14 days display a stale-check prompt. When
  the open bottle's estimated balance reaches `0`, Tonight displays a daytime prompt asking
  whether another bottle was opened. **How estimated** discloses the inputs and counts.
- **Night Mode, Pre-Sleep, Setup, and legacy cleanup:** Every supply sheet applies
  `nightModePresentation()`. During an active post-Dose-1 night, Tonight collapses supply to
  one muted single-line disclosure without banners or prompts. Pre-Sleep Check shows a single
  compact row (`Opened a bottle?`) that opens the confirmation sheet directly, highlights
  when 2 nights or fewer remain (D4), and stays read-only on historical questionnaire edits.
  Settings → Medications retires the duplicate editable snapshot form in favor of **Open
  Supply** while preserving read-only **Past snapshots** and Studio `inventory.csv` exports
  (D5). Setup Wizard replaces its obsolete bottle/mg inputs with **Set up supply** / **Do
  this later** (D6).
- **Exports:** `supplyStateJSON` and the Studio `Bottle & Supply` workbook sheet retain
  shelf checks, dose plans, losses, opening-date corrections, and refill workflow history.
