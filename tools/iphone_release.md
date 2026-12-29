# DoseTap iPhone Release packaging

From the repository root on macOS with Xcode and Python 3, run

```sh
python3 -B tools/tests/iphone_release_test.py
python3 -B tools/iphone_release.py settings
python3 -B tools/iphone_release.py fixture
```

`settings` checks the resolved Release configuration. `fixture` checks and discards an unsigned generic iOS archive using CI pins.
Record the commit, working-tree status, version, staged input hash and executable hash for each run.

The tool copies working versions of tracked build inputs into a private temporary directory with separate DerivedData and the CI
`Secrets.template.swift` stub. Add new inputs to Git before packaging. The original `DoseTap` scheme remains Watch-enabled.
Only the generated project sets `DOSETAP_IPHONE_ONLY`, selects family 1 and disables Mac and XR compatibility destinations.
It removes the Watch target, dependency, embedding and live phone bridge while keeping SQLite receipt history.
It drops only the known scheduled-export identifier and processing mode. Changes to those declarations require review.
The archived plist must omit both background keys and keep broad Files access disabled.

## Sign an archive

Use a clean, reviewed commit, the approved `DOSETAP_CERT_PINS` environment, existing signing setup and a new private output path.

```sh
python3 -B tools/iphone_release.py archive "$HOME/DoseTap-iPhone.xcarchive"
```

Signing records HEAD and requires a clean checkout before staging, after tagged preflight and before saving the archive. It rejects CI pins, verifies unchanged build inputs and preserves the Xcode pin phase.
It verifies the product, privacy manifest, pins, signature and local entitlements before saving. It never installs or uploads.
App Store availability, distribution, runtime and owner acceptance remain subject to the
[release checklist](../docs/RELEASE_CHECKLIST.md) and [production gates](../docs/PRODUCTION_READINESS_CHECKLIST.md).
