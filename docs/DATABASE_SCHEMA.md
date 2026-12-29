# DoseTap database schema

Status: Current human-readable schema authority
Last verified: 2026-09-02
SQLite user_version: 5
Executable source: `ios/DoseTap/Storage/EventStorage+Schema.swift`
Version constant: `EventStorage.schemaUserVersion` in `ios/DoseTap/Storage/EventStorage.swift`

The executable DDL and migrations remain decisive if this document drifts. `EventStorage` uses system SQLite, enables foreign keys, and requests WAL journal mode when the database opens.

The current schema contains 17 application tables plus the internal `schema_migrations` ledger.

DOSETAP-50 adds optional `lastFood` inside `pre_sleep_logs.answers_json` and `pre.food.last.*` responses inside `checkin_submissions.responses_json`; no columns or schema version change. See the data dictionary for missingness, timestamps, and legacy compatibility. The two representations save in the existing questionnaire transaction, including historical correction provenance.

## Session and event tables

### `sleep_events`

| Column | SQLite declaration | Meaning |
| --- | --- | --- |
| `id` | `TEXT PRIMARY KEY` | Event identity |
| `event_type` | `TEXT NOT NULL` | Stored sleep-event value; SQLite does not enforce a closed enum |
| `timestamp` | `TEXT NOT NULL` | Absolute event instant, stored as ISO 8601 text |
| `session_date` | `TEXT NOT NULL` | Dosing-night grouping key |
| `session_id` | `TEXT` | Stable session identity when linked |
| `color_hex` | `TEXT` | Optional presentation color |
| `notes` | `TEXT` | Optional user text |
| `created_at` | `TEXT DEFAULT CURRENT_TIMESTAMP` | Row creation time |

#### Event vocabulary

The table intentionally accepts forward-compatible strings. `SleepEventType` in `ios/Core/SleepEvent.swift` defines a 13-case DoseCore compatibility model, while `EventType` in `ios/DoseTap/EventType.swift` normalizes the broader app vocabulary and preserves unknown values. `UserSettingsManager.allAvailableEvents` defines the current Quick Log customization choices. `docs/SSOT/constants.json` mirrors the DoseCore subset and is not a database constraint.

| Swift case | Stored wire value | Category | Default cooldown seconds |
| --- | --- | --- | --- |
| `bathroom` | `bathroom` | physical | 60 |
| `water` | `water` | physical | 60 |
| `snack` | `snack` | physical | 60 |
| `inBed` | `in_bed` | sleep cycle | 0 |
| `lightsOut` | `lights_out` | sleep cycle | 0 |
| `wakeFinal` | `wake_final` | sleep cycle | 0 |
| `wakeTemp` | `wake_temp` | sleep cycle | 0 |
| `anxiety` | `anxiety` | mental | 0 |
| `dream` | `dream` | mental | 0 |
| `heartRacing` | `heart_racing` | mental | 0 |
| `noise` | `noise` | environment | 0 |
| `temperature` | `temperature` | environment | 0 |
| `pain` | `pain` | environment | 0 |

Nap tracking is represented by paired `nap_start` and `nap_end` event strings. Those values are supported by the app normalizer but are not cases in the DoseCore compatibility enum.

### `dose_events`

| Column | SQLite declaration | Meaning |
| --- | --- | --- |
| `id` | `TEXT PRIMARY KEY` | Medication action identity |
| `event_type` | `TEXT NOT NULL` | Dose 1, Dose 2, extra dose, skip, or snooze action |
| `timestamp` | `TEXT NOT NULL` | Absolute action instant |
| `session_date` | `TEXT NOT NULL` | Dosing-night grouping key |
| `session_id` | `TEXT` | Stable session identity |
| `metadata` | `TEXT` | JSON metadata, including policy and source fields when present |
| `created_at` | `TEXT DEFAULT CURRENT_TIMESTAMP` | Row creation time |
| `is_hazard` | `INTEGER DEFAULT 0` | Added by migration for hazard classification |

### `current_session`

Single-row projection for the active session.

| Column | SQLite declaration |
| --- | --- |
| `id` | `INTEGER PRIMARY KEY CHECK (id = 1)` |
| `dose1_time` | `TEXT` |
| `dose2_time` | `TEXT` |
| `snooze_count` | `INTEGER DEFAULT 0` |
| `dose2_skipped` | `INTEGER DEFAULT 0` |
| `session_date` | `TEXT NOT NULL` |
| `session_id` | `TEXT` |
| `session_start_utc` | `TEXT` |
| `session_end_utc` | `TEXT` |
| `updated_at` | `TEXT DEFAULT CURRENT_TIMESTAMP` |
| `terminal_state` | `TEXT` added by migration |
| `pending_alarm_event_id` | Nullable original reviewed Dose 1 event ID awaiting initial alarm handoff |

The transactional consistency rules between this projection and `dose_events` are in `docs/SSOT/dose-state-persistence.md`.

### `sleep_sessions`

| Column | SQLite declaration |
| --- | --- |
| `session_id` | `TEXT PRIMARY KEY` |
| `session_date` | `TEXT NOT NULL` |
| `start_utc` | `TEXT NOT NULL` |
| `end_utc` | `TEXT` |
| `terminal_state` | `TEXT` |
| `created_at` | `TEXT DEFAULT CURRENT_TIMESTAMP` |
| `updated_at` | `TEXT DEFAULT CURRENT_TIMESTAMP` |

## Check-in tables

### `pre_sleep_logs`

| Column | SQLite declaration |
| --- | --- |
| `id` | `TEXT PRIMARY KEY` |
| `session_id` | `TEXT` |
| `created_at_utc` | `TEXT NOT NULL` |
| `local_offset_minutes` | `INTEGER NOT NULL` |
| `completion_state` | `TEXT NOT NULL DEFAULT 'partial'` |
| `answers_json` | `TEXT NOT NULL DEFAULT '{}'` |
| `created_at` | `TEXT DEFAULT CURRENT_TIMESTAMP` |

### `morning_checkins`

| Column | SQLite declaration |
| --- | --- |
| `id` | `TEXT PRIMARY KEY` |
| `session_id` | `TEXT NOT NULL` |
| `timestamp` | `TEXT NOT NULL` |
| `session_date` | `TEXT NOT NULL` |
| `sleep_quality` | `REAL NOT NULL DEFAULT 3` |
| `feel_rested` | `TEXT NOT NULL DEFAULT 'moderate'` |
| `grogginess` | `TEXT NOT NULL DEFAULT 'mild'` |
| `sleep_inertia_duration` | `TEXT NOT NULL DEFAULT 'fiveToFifteen'` |
| `dream_recall` | `TEXT NOT NULL DEFAULT 'none'` |
| `has_physical_symptoms` | `INTEGER NOT NULL DEFAULT 0` |
| `physical_symptoms_json` | `TEXT` |
| `has_respiratory_symptoms` | `INTEGER NOT NULL DEFAULT 0` |
| `respiratory_symptoms_json` | `TEXT` |
| `mental_clarity` | `INTEGER NOT NULL DEFAULT 5` |
| `mood` | `TEXT NOT NULL DEFAULT 'neutral'` |
| `anxiety_level` | `TEXT NOT NULL DEFAULT 'none'` |
| `stress_level` | `INTEGER` |
| `stress_context_json` | `TEXT` |
| `readiness_for_day` | `INTEGER NOT NULL DEFAULT 3` |
| `had_sleep_paralysis` | `INTEGER NOT NULL DEFAULT 0` |
| `had_hallucinations` | `INTEGER NOT NULL DEFAULT 0` |
| `had_automatic_behavior` | `INTEGER NOT NULL DEFAULT 0` |
| `fell_out_of_bed` | `INTEGER NOT NULL DEFAULT 0` |
| `had_confusion_on_waking` | `INTEGER NOT NULL DEFAULT 0` |
| `used_sleep_therapy` | `INTEGER NOT NULL DEFAULT 0` |
| `sleep_therapy_json` | `TEXT` |
| `timing_context_json` | `TEXT` |
| `notes` | `TEXT` |
| `created_at` | `TEXT DEFAULT CURRENT_TIMESTAMP` |

### `checkin_submissions`

Normalized, versioned questionnaire responses.

| Column | SQLite declaration |
| --- | --- |
| `id` | `TEXT PRIMARY KEY` |
| `source_record_id` | `TEXT NOT NULL` |
| `session_id` | `TEXT` |
| `session_date` | `TEXT NOT NULL` |
| `checkin_type` | `TEXT NOT NULL` |
| `questionnaire_version` | `TEXT NOT NULL` |
| `user_id` | `TEXT NOT NULL` |
| `submitted_at_utc` | `TEXT NOT NULL` |
| `local_offset_minutes` | `INTEGER NOT NULL` |
| `responses_json` | `TEXT NOT NULL` |
| `created_at` | `TEXT DEFAULT CURRENT_TIMESTAMP` |

Unique constraint: `UNIQUE(source_record_id, checkin_type)`.

`night_outcome` submissions use version `night_outcome.v1` and the stable treatment-night session ID as `source_record_id`. Their JSON contains `answers`, UTC `recordedAt`, and prior-answer `revisions` with correction reasons. Answers include explicit Dose 2 wake method, nullable backup-alarm status, following-day type, optional final-awakening time, and nullable 0–10 sleepiness plus assessment time. This is separate from legacy morning-questionnaire 1–5 sleepiness. No schema migration or medication row is involved; generic submission export retains the versioned JSON.

DOSETAP-56 adds optional `answers.reviewedSleepWindow` with version, stable session identity, reviewed absolute bounds, entry-zone/offset provenance and review time. Existing JSON revisions retain corrected or removed windows; see the data dictionary. The window does not replace final awakening or certify sleep/source coverage. No columns, tables or schema version change.

### `daytime_checkins` (DOSETAP-58)

Schema initialization creates this table with the other diary collections.
Earlier main-branch builds created it lazily and wrote a
`native_daytime_checkins_v1` migration receipt; that receipt is retained
metadata and no longer changes behavior.

| Column | Meaning |
| --- | --- |
| `revision_id` | Text primary key for one immutable revision |
| `observation_id` | Stable observation UUID shared by original and corrections |
| `payload` | Validated build-108 JSON, including Unix-second times and original timezone |

An identical revision retry is idempotent. A correction must keep the
current revision's occurrence, context, note, event review, prompt and source
links. History and manual exports preserve prior revisions and their original
payloads. Clear All Data includes this table with every other diary
collection and still refuses a database that contains an unknown table.

## Medication and inventory tables

### Independent prescription preset ledger (DOSETAP-74)

Additive tables, created without rewriting existing rows or changing `user_version=5`:

- `medication_preset_revisions`: `id TEXT PRIMARY KEY`, `preset_id TEXT NOT NULL`,
  `predecessor_id TEXT`, `recorded_at_utc TEXT NOT NULL`, `payload TEXT NOT NULL`.
- `confirmed_medication_administrations`: `id TEXT PRIMARY KEY`,
  `revision_id TEXT NOT NULL REFERENCES medication_preset_revisions(id)`,
  `recorded_at_utc TEXT NOT NULL`, `occurred_at_utc TEXT`, `payload TEXT NOT NULL`.

Indexes cover preset_id and administration recording time. Strict reads verify
every indexed value against validated canonical payloads. Payload dates use
Foundation Codable reference-epoch seconds; indexed dates are ISO8601 UTC.
Clear All removes administrations before presets. Night deletion and legacy
age pruning do not select these tables. No CloudKit staging sync is provided for
this ledger in this slice. See [the full contract](SSOT/contracts/MedicationPresets.md).

### Legacy `medication_events` columns

| Column | SQLite declaration |
| --- | --- |
| `id` | `TEXT PRIMARY KEY` |
| `session_id` | `TEXT` |
| `session_date` | `TEXT NOT NULL` |
| `medication_id` | `TEXT NOT NULL` |
| `dose_mg` | `INTEGER NOT NULL` |
| `dose_unit` | `TEXT NOT NULL DEFAULT 'mg'` |
| `formulation` | `TEXT NOT NULL DEFAULT 'ir'` |
| `taken_at_utc` | `TEXT NOT NULL` |
| `local_offset_minutes` | `INTEGER NOT NULL DEFAULT 0` |
| `notes` | `TEXT` |
| `confirmed_duplicate` | `INTEGER DEFAULT 0` |
| `created_at` | `TEXT DEFAULT CURRENT_TIMESTAMP` |

### `inventory_snapshots`

This is an export and Studio inventory snapshot. Its legacy `next_refill_date` field does not mean DoseTap requests or manages refills.

| Column | SQLite declaration |
| --- | --- |
| `id` | `TEXT PRIMARY KEY` |
| `as_of_utc` | `TEXT NOT NULL` |
| `medication_name` | `TEXT NOT NULL` |
| `bottles_remaining` | `INTEGER NOT NULL DEFAULT 0 CHECK (bottles_remaining >= 0)` |
| `doses_remaining` | `INTEGER NOT NULL DEFAULT 0 CHECK (doses_remaining >= 0)` |
| `estimated_days_left` | `INTEGER` |
| `next_refill_date` | `TEXT` |
| `notes` | `TEXT` |
| `created_at` | `TEXT DEFAULT CURRENT_TIMESTAMP` |

The proposed supply-cycle notification is specified separately under `docs/MYWAV_DOSETAP/`. It is not a refill transaction.

## Symptom tables

### `symptom_events`

| Column | SQLite declaration |
| --- | --- |
| `id` | `TEXT PRIMARY KEY` |
| `session_id` | `TEXT` |
| `session_date` | `TEXT NOT NULL` |
| `phase` | `TEXT NOT NULL` |
| `source` | `TEXT NOT NULL` |
| `source_record_id` | `TEXT` |
| `source_entry_key` | `TEXT` |
| `kind` | `TEXT NOT NULL` |
| `noticed_at` | `TEXT NOT NULL` |
| `severity_0_10` | `INTEGER`, null or 0 through 10 |
| `sleep_disruption` | `INTEGER NOT NULL DEFAULT 0`, constrained to 0 or 1 |
| `still_present` | `INTEGER NOT NULL DEFAULT 0`, constrained to 0 or 1 |
| `functional_impact` | `TEXT` |
| `note` | `TEXT` |
| `schema_version` | `INTEGER NOT NULL DEFAULT 1` |
| `app_version` | `TEXT NOT NULL` |
| `created_at` | `TEXT NOT NULL` |

### `symptom_locations`

| Column | SQLite declaration |
| --- | --- |
| `id` | `TEXT PRIMARY KEY` |
| `event_id` | `TEXT NOT NULL` |
| `body_side` | `TEXT NOT NULL` |
| `body_region_id` | `TEXT NOT NULL` |
| `anatomy_layer` | `TEXT NOT NULL` |
| `precision` | `TEXT NOT NULL` |
| `confidence` | `TEXT NOT NULL` |

Foreign key: `event_id` references `symptom_events(id)` with cascade delete.

### `body_map_points`

| Column | SQLite declaration |
| --- | --- |
| `id` | `TEXT PRIMARY KEY` |
| `location_id` | `TEXT NOT NULL` |
| `map_id` | `TEXT NOT NULL` |
| `normalized_x` | `REAL NOT NULL`, constrained to 0 through 1 |
| `normalized_y` | `REAL NOT NULL`, constrained to 0 through 1 |
| `zoom_level` | `REAL NOT NULL DEFAULT 1.0 CHECK (zoom_level > 0.0)` |
| `body_view` | `TEXT NOT NULL` |

Foreign key: `location_id` references `symptom_locations(id)` with cascade delete.

### `symptom_command_log`

| Column | SQLite declaration |
| --- | --- |
| `idempotency_key` | `TEXT PRIMARY KEY` |
| `command_type` | `TEXT NOT NULL` |
| `source` | `TEXT NOT NULL` |
| `source_record_id` | `TEXT` |
| `source_entry_key` | `TEXT` |
| `session_id` | `TEXT` |
| `session_date` | `TEXT` |
| `status` | `TEXT NOT NULL` |
| `created_event_id` | `TEXT` |
| `error_code` | `TEXT` |
| `created_at` | `TEXT NOT NULL` |
| `completed_at` | `TEXT` |

### `symptom_summaries`

| Column | SQLite declaration |
| --- | --- |
| `session_date` | `TEXT PRIMARY KEY` |
| `session_id` | `TEXT` |
| `symptom_count` | `INTEGER NOT NULL` |
| `highest_severity` | `INTEGER` |
| `sleep_disruption_count` | `INTEGER NOT NULL` |
| `still_present_count` | `INTEGER NOT NULL` |
| `summary_hash` | `TEXT NOT NULL` |
| `rebuilt_at` | `TEXT NOT NULL` |

## Sync and migration tables

### `cloudkit_tombstones`

| Column | SQLite declaration |
| --- | --- |
| `key` | `TEXT PRIMARY KEY` |
| `record_type` | `TEXT NOT NULL` |
| `record_name` | `TEXT NOT NULL` |
| `created_at` | `TEXT NOT NULL` |

This table supports the staging CloudKit path. Its presence does not mean CloudKit is enabled in the shipping `DoseTap` target.

### `schema_migrations`

| Column | SQLite declaration |
| --- | --- |
| `id` | `TEXT PRIMARY KEY` |
| `applied_at` | `TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP` |

This ledger is the sole authority for one-time data migration state. App preferences never skip a missing database migration. Each operation commits atomically with its ledger entry; failure rolls back and remains eligible for retry. Legacy medication rows in sleep_events are removed only when an exact canonical dose event already represents them; unmatched rows remain available for owner review.

## Indexes

Current indexes cover session date, session ID, event type, timestamps, normalized submission type/time, tombstone creation, medication identity/time, inventory snapshot time/medication, and symptom source/parent/status fields. The exact list is the `CREATE INDEX` block in `EventStorage+Schema.swift` and is checked by storage integration tests.

## Migration behavior

Initialization currently:

1. creates missing tables and indexes;
2. adds supported missing columns after checking `PRAGMA table_info`;
3. backfills missing session IDs;
4. normalizes legacy event aliases and removes medication vocabulary from `sleep_events`;
5. converts legacy date-shaped session IDs to deterministic UUIDs;
6. deduplicates legacy sleep and dose rows;
7. records one-time migrations in `schema_migrations`;
8. raises `PRAGMA user_version` to 3.

Named timezone provenance is not yet stored on every historical event row. Existing offset fields and absolute timestamps do not fully replace an IANA timezone identifier. This remains tracked by DOSETAP-37.

## Work/wake schedule (schema 4)

`work_wake_schedule` stores one row (`id = 1`): `payload TEXT NOT NULL` is the versioned WorkWakeSchedule JSON, and `updated_at TEXT NOT NULL` is UTC. Creation is additive and existing medication rows are unchanged. Its payload owns explicit recurring work identity, advisory-mode parameters, timezone, revision, and dated overrides; Typical Week enabled flags are not migrated to work identity. Whole-database backups include this table. Clear All Data clears it; session deletion does not. Schedule load/validation failures are surfaced to the user.

## Local supply state (schema version 5)

`supply_state` contains one row (`id INTEGER PRIMARY KEY CHECK (id = 1)`, `payload TEXT NOT NULL`). The versioned SupplyBackup JSON owns optional reminder source and correction history, plus independent bottle-start IDs, opened-at and recorded-at timestamps. Reminder dates preserve Gregorian year/month/day and local hour/minute, mode, lead days, current-device-wall-clock policy, entry timezone, enabled and handled state. Received-date mode adds 21 calendar days. No quantity is inferred from bottle starts. A single upsert commits the complete supply document; load/validation/write errors are surfaced. Reminder-only deletion preserves bottle starts and all medication data. Supply export/restore includes both reminder and bottle records; Clear All Data clears the row. The additive table does not rewrite existing medication records.


### Dashboard dose-history reviews

`dashboard_dose_reviews(observation_id TEXT PRIMARY KEY, session_date TEXT NOT NULL, payload TEXT NOT NULL)` stores versioned explicit patient count/plan review revisions independently of dose events. Reads validate the full ledger; writes compare the expected revision inside one SQLite transaction. Existing records are not backfilled. Raw local source exports include the ledger; Clear All Data removes it. Source fingerprint mismatch prevents an old confirmation from classifying changed administration evidence.

### Dashboard provider associations (local-only)

`dashboard_provider_associations` is additive: `episode_id` TEXT primary key, `provider`, `session_id`, `session_date`, `session_fingerprint`, `episode_fingerprint`, `revision`, and `recorded_at` are non-null TEXT; `(provider, session_id)` is unique. It retains an explicit reviewed relationship, never medication or measured sleep. Fingerprints revalidate every dashboard read. Clear All Data and date/session deletion remove it. Provider relationship metadata is not transferred by the nearby/cloud source snapshot.
## Independent daytime observations

`daytime_checkins(revision_id TEXT PRIMARY KEY, observation_id TEXT NOT NULL, payload TEXT NOT NULL)` stores validated versioned custom diary JSON with original and correction revisions. Index `idx_daytime_observation` groups revisions. No foreign key or operation creates a nighttime session. Clear All Data includes this table.

`daytime_events(revision_id TEXT PRIMARY KEY, event_id TEXT NOT NULL, payload TEXT NOT NULL)` retains original and corrected explicit daytime events. `idx_daytime_event` groups revisions. A check-in can reference existing stable event IDs within an explicit review interval; links do not duplicate event records. Clear All Data includes this independent ledger.
### Work-block context (version 1)

`work_block_context(id INTEGER PRIMARY KEY CHECK(id=1), payload TEXT NOT NULL)` stores the validated, versioned roster, attendance and reviewed sleep-association document. Writes compare the document revision and append history inside one transaction. It is independent of `work_wake_schedule`; raw nearby reporting includes it in the work-schedule dataset and Clear All Data removes it. See [work-block contract](SSOT/contracts/work-block-context.md).
## Physician review records
`physician_review_records(id TEXT PRIMARY KEY, kind TEXT NOT NULL, payload TEXT NOT NULL)` holds append-only completed-visit revisions (`kind=visit`, ID is revision ID) and immutable preview snapshots (`kind=report`, ID is snapshot ID). The kind CHECK permits only these values. Source records, corrections and explicit share selection remain in versioned JSON payloads; no night/session row is created. Failed writes roll back and identical retries are idempotent.
## Independent reviewed naps

`nap_diary` is an additive singleton table (`id INTEGER PRIMARY KEY CHECK(id=1)`, `payload TEXT NOT NULL`). The version1 NapDiaryDocument JSON stores append-only reviewed episodes/day reviews and an optimistic document revision. Dates use Foundation numeric seconds since2001-01-01 UTC; calendar dates and timezones are explicit. Exact SQLite TEXT bytes are decoded and validated; stale writes, replaced history and corrupt payloads fail visibly. No medication/session/alarm rows are created. Clear All Data includes the ledger; `.daytimeDiary` nearby snapshots preserve its original payload and source table without inventing a nightly association. Provider coverage remains transient and is not stored here.

### Optional daytime prompts

`daytime_prompt_state` stores one checked SQLite row (`id = 1`, JSON `payload`) containing immutable schedule versions and prompt history. It has no session or dose dependency. Writes atomically replace the ledger; failed/corrupt reads fail visibly. Clear All Data removes it. Delivery timestamps are never fabricated; intended and actual assessment timestamps remain distinct.

## Watch command receipt ledger (DOSETAP-115)

`watch_command_receipts` is an additive idempotency and watch-attribution ledger created via `CREATE TABLE IF NOT EXISTS`:

| Column | SQLite declaration |
| --- | --- |
| `command_id` | `TEXT PRIMARY KEY` |
| `kind` | `TEXT NOT NULL` |
| `transport` | `TEXT NOT NULL` |
| `issued_at_utc` | `TEXT NOT NULL` |
| `occurred_at_utc` | `TEXT` |
| `received_at_utc` | `TEXT NOT NULL` |
| `expected_session_id` | `TEXT` |
| `status` | `TEXT NOT NULL CHECK (status IN ('in_flight', 'final'))` |
| `ack_json` | `TEXT` |
| `result_event_id` | `TEXT` |
| `result_session_id` | `TEXT` |
| `updated_at_utc` | `TEXT NOT NULL` |

Index `idx_watch_receipts_received` covers `received_at_utc`. Existing medication and sleep tables are not altered. Duplicate watch command deliveries replay the stored `ack_json` without re-writing medication or sleep rows. Finalized rows are pruned after 14 days and capped at the newest 1000 rows; `in_flight` rows younger than 1 hour are retained for crash recovery. Clear All Data removes the ledger.
