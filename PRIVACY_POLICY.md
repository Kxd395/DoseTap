# Privacy Policy for DoseTap

**Last Updated:** December 29, 2026
**Status:** Repository privacy reference reviewed against app source on December 29, 2026. Hosted web deployment and legal review remain separate gates.

## Overview

DoseTap is a local-first nighttime medication diary and reminder app. DoseTap does not require an account and does not transmit your health records to DoseTap-operated servers.

DoseTap uses user-configured reminder schedules and local logging. It does not automatically adjust dose amounts or medication timing windows.

## Data Stored Locally on Your Device

When you use DoseTap on iPhone, the app stores the records you enter locally in its on-device SQLite database (using iOS after-first-unlock file protection on the database and WAL/SHM files) and app preferences in `UserDefaults`:

- Medication timing logs (Dose 1, Dose 2, explicit skips, snoozes, extra doses, edits, and corrections)
- Sleep and quick-log events (such as bathroom logs, lights out, brief wakes, and naps)
- Pre-sleep logs, morning check-ins, night-outcome entries, and independent daytime check-ins or reminders
- Sleep and work/wake schedules, optional bottle/supply entries, saved medication presets, physician visit notes, and saved report previews
- App settings and display preferences

## Optional Apple Health Access (Read-Only)

If you enable Apple Health in DoseTap Settings and grant permission in iOS, DoseTap requests **read-only** access to eight categories on demand while you use the app:

- Sleep analysis
- Heart rate
- Respiratory rate
- Heart rate variability (SDNN)
- Resting heart rate
- Blood oxygen (oxygen saturation)
- Sleeping wrist temperature (iOS 16+)
- Breathing disturbances (iOS 18+)

Saved reports and sleep associations may retain Apple Health measurements or references after access is turned off. Physician reports, manual exports and encrypted backups can contain these records. Removing local data does not remove files already shared. DoseTap never writes data to Apple Health and does not use HealthKit background delivery. Apple Health data is read for sleep and review context only. You can disable Apple Health use in DoseTap Settings or change or revoke access in iOS Settings > Privacy & Security > Health.

## Paired Device Transfers

### Apple Watch Companion in development builds (`DoseTapWatch`)

The iPhone-only edition omits the companion and its transfers. When `DoseTapWatch` is installed on a paired Apple Watch, iPhone activates Apple WatchConnectivity (`WCSession`) and sends local snapshots directly between your paired iPhone and Apple Watch without using a DoseTap server.

- Snapshots include current night status, dose timestamps and unknown-time flags, active alarm target and reminder state, snooze counts, recent nighttime sleep events, cooldowns, appearance/haptics settings, and recent command acknowledgments.
- The Watch stores its latest cached snapshot (`snapshot.json`) and any pending non-medication sleep-event queue (`pending-queue.json`) locally in the Watch app container with after-first-unlock file protection.
- Medication actions (`Dose 1`, `Dose 2`, `Snooze`, `Skip`) require a live reachable iPhone and are never queued offline. Non-medication sleep events (`Bathroom`, `Water`, `Brief Wake`, `Lights Out`) may queue on the Watch until iPhone receives them.
- To stop paired Watch transfers, remove DoseTap from your Apple Watch in the Apple Watch app. Removing the app removes its local Watch cache; any Apple Watch backup created by iOS when unpairing is managed separately by Apple.

### Nearby iPad Dashboard in development builds (`Connect iPad Dashboard`)

The iPhone Store edition omits Nearby, local-network discovery and its permissions. Development editions include an optional, user-initiated, foreground-only transfer over your local network to a separate read-only iPad dashboard app.

- Connection starts only when you open Settings > Connect iPad Dashboard, accept the connection request, and confirm a matching six-digit pairing code on both devices.
- The iPad receives a read-only reporting snapshot and cannot modify phone records or alarms.
- Including recent Apple Health sleep evidence (previous 30 elapsed days of sleep stages, timestamps, and source/device descriptions) is optional and off by default for each connection.
- Ending the connection, leaving the screen, or backgrounding the app stops the nearby session.

## Optional On-Device Diagnostics

Both on-device diagnostic features are **off by default** and never upload data automatically:

- **On-Device Usage Diagnostics** stores up to 1,000 local app, dose, and sleep timing event records in `Documents/analytics_events.json`. Turning it off in Settings stops new entries immediately.
- **Diagnostic Logging** writes per-session troubleshooting logs (`meta.json`, `events.jsonl`, `errors.jsonl`) to `Documents/diagnostics/sessions/`. Tier 1 records safety and lifecycle events (app lifecycle, dose and alarm timestamps, window phases, timezone changes, undo actions). Tier 2 (enabled by default when Diagnostic Logging is turned on, and toggleable separately in Settings) records session context (sleep-event types, pre-sleep logs, check-in timing, session flow).
- Turning on the single toggle during first-run Setup enables both On-Device Usage Diagnostics and Diagnostic Logging (Tier 1 and Tier 2). You can control or disable each separately in Settings > Privacy & Diagnostics.
- Diagnostic session logs exclude free-text diary notes and medication mg amounts. Session folders older than 14 days are pruned automatically on app launch, and you can delete all diagnostic session logs manually in Settings > Privacy & Diagnostics > Diagnostic Logging.
- You can share diagnostic logs by exporting a diagnostic ZIP. Full exports may also include diagnostic timing details.

## Other Integrations

- **Prescribing information.** If you tap the XYWAV label in Last food or Amounts & preparations, your browser opens DailyMed at the U.S. National Library of Medicine. The link includes only the public label identifier. DoseTap sends no diary entries with it. DailyMed's privacy policy applies when you visit.

- **WHOOP:** WHOOP integration is disabled in shipping Release builds. No production WHOOP access or network transfer occurs in shipping builds. Integration code exists only in Debug development builds pending separate production review and token-brokering architecture.
- **CloudKit Sync:** Automatic iCloud/CloudKit sync is disabled in the shipping local-first `DoseTap` target.

## Recovery in the iPhone Store edition

Starting with the 0.5.4 (122) candidate, DoseTap asks iOS to exclude the local SQLite diary and related database files, reusable health preferences, temporary recovery files and diagnostics from system backup. Apple controls actual backup behavior. Development builds keep the previous live diary backup policy. Older copies may remain in earlier backups. The iPhone edition has no app-managed cloud sync.

For recovery, use Settings > Data Management > Manage History > Create Encrypted Local Backup. Save a recent file off the phone and keep its passphrase separately. DoseTap cannot recover that passphrase or confirm that the file was saved. Without both, losing your phone or deleting the app could mean losing your diary. Restore From Encrypted Backup replaces the diary. It does not recreate all preferences, permissions, the Apple Health library or device alarms. Recheck reminders after a restore.

## Exports, Backups, Retention, and Deletion

- **Review captures** can be saved to Photos with add-only permission. Photos settings control syncing. Copy puts an image on the local clipboard for up to five minutes. Other apps and recipients can retain copies.

- **Manual exports and encrypted backups:** Excel workbooks, Studio bundles, physician reports, diagnostic ZIPs, and passphrase-encrypted local backups are created only when you initiate them and shared only to destinations you choose through iOS.
- **Scheduled local exports (development builds only):** If you turn on Scheduled Export (off by default), iOS background processing writes local Studio ZIP subsets to `Documents/DoseTap Exports` on your device without external uploads or provider fetches.
- **Retention and manual deletion:** Your diary and medication logs stay on your device until you delete them (individual nights, Clear Tonight's Events, Clear Data Older Than 30 Days, Clear All Event History, or Clear All Data in Settings) or uninstall the app. Finalized Watch command receipts prune after 14 days (capped at 1,000 entries), usage diagnostics cap at 1,000 entries, and diagnostic session folders prune after 14 days on launch.
- **Scope of Clear All Data:** Clear All Data deletes local SQLite diary history and resets app preferences, while retaining existing diagnostic session files, local usage diagnostic files, exported files, and Apple Health records.
- **Uninstalling and OS backups:** Deleting DoseTap removes its local app sandbox. Apple controls system backups and any earlier Watch backups. Apple Health records and files you save to external destinations (such as Files, Mail, or iCloud Drive) are managed separately by iOS and your device settings.

## No Third-Party Tracking or Data Sales

DoseTap does not sell your personal or health information and does not include third-party advertising networks, third-party analytics SDKs, or data-broker sharing.

## Children's Privacy

DoseTap is not directed to children under 13, and DoseTap does not operate user accounts or collect personal information on DoseTap servers.

## Contact

For support or privacy questions, contact:

- Email: [support@dosetap.app](mailto:support@dosetap.app)
- In-app: Settings > About DoseTap > Support
