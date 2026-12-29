# TestFlight distribution guide

Status: Current external-service runbook
Last verified against Apple documentation: 2026-12-29

Use the offline iPhone edition for TestFlight. The ordinary Xcode project includes other development targets. Selecting Archive there can produce a different product.

## Prerequisites

- An App Store Connect app record for bundle ID `com.dosetap.ios` must exist before upload.
- The person uploading needs an App Store Connect role that Apple permits to upload builds.
- Current agreements, signing certificates, provisioning profiles, privacy disclosures, export-compliance answers, and required metadata must be ready.
- Review [production gates](PRODUCTION_READINESS_CHECKLIST.md) and the [release checklist](RELEASE_CHECKLIST.md). Record outstanding beta tests separately from blockers to distribution or public release.
- `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` must identify a new upload as required by App Store Connect.

Apple's current references:

- [Create an app record](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/)
- [Upload builds](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)
- [TestFlight overview](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview)

## 1. Verify the candidate

Use a clean checkout with a reviewed commit and the correct signing team. Follow the [offline packaging instructions](../tools/iphone_release.md). Run the version check, packaging tests and unsigned archive check.

```sh
bash tools/check_app_version.sh
python3 -B tools/tests/iphone_release_test.py
python3 -B tools/iphone_release.py settings
python3 -B tools/iphone_release.py fixture
```

The generated project has no API client, server pins, Watch target or Nearby reporting. The generic network-enabled release and its tag workflow still require approved server pins. Never supply fabricated pins.

## 2. Create the local archive

```sh
umask 077
archive_root="$(mktemp -d "$HOME/DoseTap-release.XXXXXXXX")"
python3 -B tools/iphone_release.py archive "$archive_root/DoseTap-iPhone.xcarchive"
open "$archive_root/DoseTap-iPhone.xcarchive"
```

The signed command runs the release preflight for the offline source fingerprint, checks the product and preserves the version. A development-signed archive is an intermediate artifact.

## 3. Verify distribution eligibility

Confirm the team, bundle identifier, version, build, phone-only family, executable and symbol UUIDs, HealthKit entitlement, absence of iCloud and companion content, privacy report and [encryption declaration](IPHONE_STORE_SUBMISSION.md). Use Organizer to validate against the intended App Store Connect record. Preserve build numbers. Check the distribution signature and ensure the final profile does not enable debugging. Xcode supports [cloud-managed signing](https://developer.apple.com/help/account/certificates/cloud-managed-certificates/) for eligible accounts. Do not revoke a working certificate to obtain another.

To verify the actual distribution signer before upload, export an App Store Connect IPA from this archive. Use the same reviewed checkout. Pass the archive and the local Xcode export to the verifier.

```sh
python3 -B tools/verify_iphone_distribution.py "$archive_root/DoseTap-iPhone.xcarchive" "$archive_root/export/DoseTap.ipa"
```

Save the JSON receipt with the private release evidence. The check compares the iPhone payload, binary UUID and symbols, signing certificate, entitlements, provisioning profile, privacy manifest and executable restrictions. It extracts a trusted local export in a temporary directory and makes no upload. Apple validation and TestFlight processing have separate receipts.

If validation or the account fails, preserve the error and stop the upload. Resolve expired agreements with the account holder. Do not switch to another team or bundle identifier to get past an error.

## 4. Upload with Xcode

Apple's current Xcode workflow is:

1. Select the archive in Organizer.
2. Choose Distribute App.
3. Choose App Store Connect.
4. Choose Upload.
5. Review distribution and signing options.
6. Review the certificate, provisioning profile, and entitlements.
7. Upload.

See [Upload an app to App Store Connect](https://help.apple.com/xcode/mac/current/en.lproj/dev442d7f2ca.html).

Transporter and authenticated command-line upload options also exist, but Xcode Organizer is the maintained default for this project. Do not place an Apple Account password in a shell command or repository file.

## 5. Wait for processing and review warnings

The upload must finish processing before it can be assigned to testers. In App Store Connect, open the TestFlight tab and review build status, warnings, export-compliance state, and crash-symbol availability. A `Complete` upload status is not product acceptance.

## 6. Configure testing

- Provide beta description, feedback contact, and what-to-test notes.
- Use the approved internal testing scope. Obtain separate approval before adding testers, inviting an external group or requesting public review.
- External testing may require Beta App Review.
- Confirm supported device and OS coverage from the build metadata.
- Record which build, group, and acceptance script each tester used.

Apple currently permits up to 100 internal App Store Connect users and up to 10,000 external testers. A TestFlight build is testable for up to 90 days. Recheck those limits in Apple's TestFlight overview before relying on them.

## 7. DoseTap acceptance

TestFlight distribution must retain explicit evidence for:

- committed Dose 1 and Dose 2 surviving process termination;
- notification scheduling and recovery;
- Apple Health permission and real-data states;
- Dashboard, History, Night Review, and export parity for the same night;
- timezone display and travel behavior;
- Clear All Data and credential disconnect behavior;
- VoiceOver, Dynamic Type, contrast, and reduced motion;
- crash and diagnostic review without health-data leakage.

Record failures in Plane. Do not reconstruct missing medication records from indirect evidence.
