# Packaging the offline iPhone edition

Use this path for the iPhone App Store candidate. The normal Xcode project also builds development features, including a Watch companion. Its Archive action produces a different product.

## Check the generated target

From the reviewed checkout on a Mac with Xcode, Python 3 and no network pin variables set, run

```sh
python3 -B tools/tests/iphone_release_test.py
python3 -B tools/iphone_release.py settings
python3 -B tools/iphone_release.py fixture
```

The builder stages only tracked build inputs in a private temporary directory. It substitutes the reviewed template for local secrets and builds with separate DerivedData. Add any intended new source files to Git before testing. The fixture checks an unsigned generic iOS archive, prints the staged source and executable SHA-256 values, then discards it.

The generated target uses Release, `DOSETAP_IPHONE_ONLY`, family 1 and local HealthKit entitlements. It omits the Watch target and bridge, Nearby iPad reporting, WHOOP access, cloud and API clients, local network discovery and scheduled export. Local history remains readable. Mac and XR compatibility destinations, broad Files access and background processing stay disabled.

The generic project and normal tag workflow still require approved certificate pins. The offline target has no DoseTap server connection to pin. Its separate build phase checks the reduced package manifest, permissions and encryption declaration. The builder rejects unexpected embedded products, known client imports, network frameworks and endpoints in the resulting executable. Review new dependencies and transport changes before shipping. These checks cannot establish the behavior of arbitrary code.

## Create a signed archive

Begin at a clean, reviewed commit and choose a new private path. Keep the archive and export logs outside the repository.

```sh
umask 077
archive_root="$(mktemp -d "$HOME/DoseTap-release.XXXXXXXX")"
python3 -B tools/iphone_release.py archive "$archive_root/DoseTap-iPhone.xcarchive"
```

The builder invokes the release checks with the resolved version and a fingerprint of the offline input tree. A separate staging pass must reproduce the digest. It checks the source revision and clean status again before saving, and verifies the signature, team, identifier, entitlement subset, privacy manifest and product structure. Record the revision, version, build, both hashes and signer class.

Automatic signing can produce a development-signed archive. Use the [TestFlight guide](../docs/TESTFLIGHT_GUIDE.md) to validate distribution signing, upload and processing as separate steps. The archive command stops before installation or upload. For the privacy and encryption review see the [iPhone submission record](../docs/IPHONE_STORE_SUBMISSION.md).
