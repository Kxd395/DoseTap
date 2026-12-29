# iPhone App Store submission record

Candidate 0.5.5 (125) for `com.dosetap.ios`. These are proposed answers for the [offline iPhone build](../tools/iphone_release.md). Recheck them against the exact exported product, seller practices and territory choices each time. Record the answers Apple accepted separately.

## Public credit

Use `2025 Kevin Dial` in App Store Connect. Apple supplies the copyright symbol. The iPhone archive and exported app must credit the same owner and year. This credit identifies the owner of the app. It does not imply ownership of the external prescribing information or endorsement by the labeler, NIH or NLM.

## What the reviewer can test

Use fictional records. In Settings > Weekly Schedule, turn on Set working days and Use in Morning Check-In. Choose workdays, optionally set hours, and save. A new morning shows the shift that starts on its wake date. Choose Change for this check-in to edit hours or mark the date off without changing the week. No work schedule is required. This choice never records a dose or starts an alarm.

DoseTap is a personal iPhone diary for recording prescribed nighttime medication, sleep, awakenings and follow-up observations. No login, connected device or Apple Health data is required to use the diary. Test with fictional records on an isolated device.

1. Complete setup. Leave optional permissions off to check manual entry. There is no preselected prescription. An inventory estimate depends on an entered prescription and supply information.
2. In Settings, open Locked-phone alarm setup & test. Schedule the one-minute test and lock the device. The test requires permission on supported systems. Opening or stopping a reminder cannot confirm a dose.
3. Review Tonight, then History, Morning Check-In and the physician report. A dose record requires an explicit action. Late and retrospective entries describe what happened. The app does not determine whether to take medication.
4. In Settings, open Data Management and Manage History. Create an encrypted backup with a unique passphrase. Restore only on a disposable test installation because restore replaces data. Verify that an incorrect passphrase leaves the diary unchanged.

Use only screenshots taken with fictional records and without personal or provider data. Keep the website's separately consented examples out of App Store Connect. Check text truncation, version and actual availability of every pictured feature on this build.

## App privacy

Last food and Amounts & preparations use the same [DailyMed label](https://dailymed.nlm.nih.gov/dailymed/drugInfo.cfm?setid=1e0ae43a-037f-42af-8e23-a0e51d75abe8). Both links open externally. Neither link includes diary values or user identifiers. Verify the signed package excludes the old manufacturer PDF link. Recheck the privacy answers and content rights if the app begins downloading or embedding outside content.

Apple validation reported 90683 when the HealthKit-enabled archive included only the read purpose string. The Store product now includes both strings. The second explains that the diary never writes to Apple Health. The authorization request passes an empty set of write types. Confirm the two strings on the exported product and inspect the permission sheet during device testing.

- Proposed label for this build is **Data Not Collected** with tracking disabled. The application does not send the diary, diagnostics, analytics, health records or identifiers to the developer or an SDK partner. Check the distribution archive and any change in support or analytics practices before confirming the label.
- HealthKit is optional and read-only. The local diary, reports and backups can contain sensitive data. Revoking access prevents future reads. It does not erase copies already saved. Local processing alone does not constitute collection under [Apple's privacy definitions](https://developer.apple.com/app-store/app-privacy-details/).
- The privacy manifest declares no tracking, no tracking domains and no collected data types. Retain the required reasons for preferences and file timestamps. Recheck the generated Xcode privacy report after any SDK, storage or entitlement change.
- The iPhone edition requests backup exclusion for the diary, database companions, protected health preferences and diagnostic files. A lost phone can mean lost records. Remind people to keep a separate encrypted recovery file and store its passphrase separately. Previous system backups and files already shared are outside the app's control. An exported report cannot restore a diary.
- Users decide whether to share files. Support email is optional. Review the contents before sending. Confirm the published [privacy policy](https://dosetap.app/privacy/) and [support page](https://dosetap.app/support/) with the seller, including how received messages are handled. Reassess disclosures if support ever collects information through the app.
- No Watch companion, Nearby iPad reporting, WHOOP integration, remote account, automatic cloud sync or scheduled export in this package.

## Encryption review

The app uses encryption. The encrypted recovery file uses Apple's CryptoKit AES-GCM and CommonCrypto PBKDF2, with system randomness. Hashing and key storage use platform services. The iPhone package has no third-party cryptographic library, proprietary cipher, custom transport or Nearby protocol. Its generated Info.plist sets `ITSAppUsesNonExemptEncryption` to false for this platform-only implementation.

Choose the answer describing encryption supplied by Apple's operating system. If the form asks which algorithms are implemented beyond Apple's operating system, none apply to this package. Apple's [documentation table](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/) lists no App Store Connect documentation for platform-only encryption. Reassess any change to that inventory. The seller retains responsibility for territory-specific and periodic reporting obligations. The plist alone cannot establish legal compliance.

## Approval evidence

Keep the reviewed revision, signed archive and export checks, App Store Connect validation receipt, beta processing status, device observations and unresolved issues together. A development certificate, internal build or successful alarm test alone cannot establish distribution readiness. Check the [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) for safety, medical calculators, fictional screenshot records and health data before requesting public review.
