#!/usr/bin/env python3
"""Compare a private, local Xcode App Store export with its iPhone archive."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

import iphone_release as phone
from iphone_release import require


def output(*command):
    return subprocess.run(command, capture_output=True, check=True).stdout


def check_profile(profile, entitlements, team, now, leaf):
    expected = {
        "com.apple.developer.team-identifier": team,
        "com.apple.developer.healthkit": True,
        "application-identifier": team + "." + phone.BUNDLE_ID,
        "get-task-allow": False,
        "beta-reports-active": True,
    }
    require(entitlements == expected, "Review changes to signed distribution entitlements")
    require(profile["TeamIdentifier"] == [team] and profile["CreationDate"] <= now < profile["ExpirationDate"],
            "Wrong team or inactive profile")
    require(not profile.get("ProvisionedDevices") and not profile.get("ProvisionsAllDevices"),
            "Device-limited or enterprise provisioning profile")
    require(leaf and leaf in profile["DeveloperCertificates"], "Distribution signer missing from profile")
    allowed = profile["Entitlements"]
    require(all(allowed.get(k) == v for k, v in expected.items()), "Profile does not match signed app")


def uuid(path):
    found = re.findall(r"^UUID: ([a-fA-F0-9-]{36}) \(([^)]+)\)", output("dwarfdump", "--uuid", path).decode(), re.M)
    require(len(found) == 1 and found[0][1] == "arm64", "Expected one arm64 image")
    return found[0][0]


def verify_distribution(archive, package):
    require(archive.suffix == ".xcarchive" and package.suffix == ".ipa", "Expected .xcarchive and .ipa")
    settings = phone.phone_project(phone.read_project())
    original = phone.verify_archive(archive, settings, signed=True)
    build_id = uuid(archive / "Products/Applications/DoseTap.app/DoseTap")
    require(build_id == uuid(archive / "dSYMs/DoseTap.app.dSYM"), "Archive symbol UUID mismatch")
    with tempfile.TemporaryDirectory(prefix="dosetap-export-check-") as private:
        payload = Path(private) / "Payload"
        # This is the trusted Xcode export from the release machine.
        output("ditto", "-x", "-k", package, private)
        app = payload / "DoseTap.app"
        require(list(payload.iterdir()) == [app] and not list(Path(private).glob("WatchKitSupport*")),
                "Unexpected payload or companion content")
        exported = phone.verify_application(app, settings, signed=True)
        require(uuid(app / "DoseTap") == build_id, "Export does not match the archived build")
        # codesign treats a space-separated optional prefix as another bundle.
        prefix = Path(private) / "signer"
        signature = subprocess.run(["codesign", "-dvvv", f"--extract-certificates={prefix}", app],
                                   capture_output=True, check=True)
        require(re.search(rb"^Authority=(?:Apple|iPhone) Distribution:", signature.stderr, re.M),
                "Expected Apple distribution signature")
        signed = plistlib.loads(output("codesign", "--display", "--entitlements", "-", "--xml", app))
        profile = plistlib.loads(output("security", "cms", "-D", "-i", app / "embedded.mobileprovision"))
        check_profile(profile, signed, settings["DEVELOPMENT_TEAM"], datetime.now(timezone.utc).replace(tzinfo=None),
                      (Path(private) / "signer0").read_bytes())
    return {"bundle": phone.BUNDLE_ID, "version": settings["MARKETING_VERSION"],
            "build": settings["CURRENT_PROJECT_VERSION"], "archiveExecutableSHA256": original,
            "distributionExecutableSHA256": exported, "ipaSHA256": hashlib.sha256(package.read_bytes()).hexdigest(),
            "arm64SymbolsMatch": True, "distributionProfile": True, "debuggingAllowed": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("package", type=Path)
    args = parser.parse_args()
    try:
        print(json.dumps(verify_distribution(args.archive, args.package), indent=2))
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError, plistlib.InvalidFileException) as error:
        sys.exit(f"Distribution check failed: {error}")
