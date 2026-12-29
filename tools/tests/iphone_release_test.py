#!/usr/bin/env python3
"""Exercise the real project graph and the iPhone archive rejection checks."""
import copy
from datetime import datetime, timedelta
import io
import os
import plistlib
import re
import subprocess
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import iphone_release as release
import verify_iphone_distribution as distribution


class DistributionTests(unittest.TestCase):
    def test_only_matching_active_store_profile_and_signed_entitlements_pass(self):
        now = datetime(2026, 12, 29)
        signed = {"com.apple.developer.team-identifier": "TESTTEAM",
                  "application-identifier": "TESTTEAM.com.dosetap.ios",
                  "get-task-allow": False, "beta-reports-active": True,
                  "com.apple.developer.healthkit": True}
        profile = dict(TeamIdentifier=["TESTTEAM"], CreationDate=now - timedelta(days=1),
                       ExpirationDate=now + timedelta(days=1), DeveloperCertificates=[b"test-leaf"],
                       Entitlements={**signed, "keychain-access-groups": ["TESTTEAM.*"]})

        def verify(info=profile, app=signed):
            distribution.check_profile(info, app, "TESTTEAM", now, b"test-leaf")

        verify()
        for change in (dict(TeamIdentifier=["OTHERTEAM"]), dict(CreationDate=now + timedelta(days=2)),
                       dict(ExpirationDate=now), dict(DeveloperCertificates=[b"different-leaf"]),
                       dict(ProvisionedDevices=["device"]), dict(ProvisionsAllDevices=True)):
            with self.subTest(change=change), self.assertRaises(ValueError):
                verify(info={**profile, **change})
        for key, value in (("get-task-allow", True), ("beta-reports-active", False),
                           ("application-identifier", "TESTTEAM.com.dosetap.staging"),
                           ("com.apple.developer.healthkit", False)):
            invalid = {**signed, key: value}
            with self.subTest(key=key), self.assertRaises(ValueError):
                verify(app=invalid)
            with self.subTest(profile_key=key), self.assertRaises(ValueError):
                verify(info={**profile, "Entitlements": invalid})
        with self.assertRaises(ValueError):
            verify(app={**signed, "com.apple.developer.icloud-services": ["CloudKit"]})


class ProjectTests(unittest.TestCase):
    def setUp(self):
        self.graph = release.read_project()
        self.obj = self.graph["objects"]
        self.phone = self.obj["H01"]

    def test_only_phone_with_original_release_settings_and_gates(self):
        original = copy.deepcopy(self.obj)
        settings = release.phone_project(self.graph)
        objects = self.graph["objects"]
        self.assertEqual([v["name"] for v in objects.values() if v["isa"] == "PBXNativeTarget"], ["DoseTap"])
        self.assertEqual(self.phone["dependencies"], [])
        self.assertEqual(self.phone["buildPhases"], ["PINPHASE01", "J01", "D01", "K01"])
        self.assertEqual(self.phone["packageProductDependencies"], ["P01"])
        self.assertEqual(objects["D01"]["files"], ["A03"])
        self.assertNotIn("DB770006", objects)
        self.assertFalse(b"DashboardTransferView" in plistlib.dumps(self.graph))
        self.assertFalse(b"DOSETAP_CERT_PINS" in plistlib.dumps(self.graph))
        for key in ("K01", "P01", "Q01"):
            self.assertEqual(objects[key], original[key])
        self.assertFalse(any(v["isa"] == "PBXTargetDependency" for v in objects.values()))
        self.assertNotIn(b"DoseTapWatch", plistlib.dumps(self.graph))
        self.assertEqual(settings["TARGETED_DEVICE_FAMILY"], "1")
        self.assertIn("DOSETAP_IPHONE_ONLY", settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"])
        for key, value in original["O02"]["buildSettings"].items():
            if key not in ("TARGETED_DEVICE_FAMILY", "SWIFT_ACTIVE_COMPILATION_CONDITIONS", "INFOPLIST_KEY_DOSETAP_CERT_PINS"):
                self.assertEqual(settings[key], value)
        sources = {objects[objects[f]["fileRef"]]["path"] for f in objects["J01"]["files"]}
        self.assertTrue({"EventStorage.swift", "SessionRepositoryWatch.swift", "EventStorage+WatchCommands.swift"} <= sources)
        self.assertFalse({"WatchConnectivityBridge.swift", "WatchCommandRouter.swift"} & sources)

    def test_project_drift_cannot_drop_a_gate_or_an_unrelated_dependency(self):
        for key, field, value in [
            ("H01", "dependencies", ["WCH_DEP01", "UI_DEP01"]),
            ("WCH_EMBED01", "files", ["WCH_EMBED_BF01", "PRIVBF01"]),
            ("PINPHASE01", "shellScript", "exit 0"),
            ("H01", "buildPhases", ["J01", "D01", "K01", "WCH_EMBED01"]),
            ("K01", "files", []),
            ("H01", "packageProductDependencies", ["P01"]),
            ("D01", "files", ["A03", "DB770005", "A03"]),
        ]:
            with self.subTest(field=field), self.assertRaises(ValueError):
                graph = copy.deepcopy(self.graph)
                graph["objects"][key][field] = value
                release.phone_project(graph)

    def test_normal_project_still_requires_valid_release_pins(self):
        phase = self.obj["PINPHASE01"]
        script = str(release.ROOT / release.VALIDATOR)
        pair = ",".join("sha256/" + c * 43 + "=" for c in "AB")
        for pins, expected in (("", b"is required"), ("bad", b"Invalid SPKI pin format"),
                               (pair, b"validation passed")):
            result = subprocess.run([phase["shellPath"], "-c", phase["shellScript"]],
                                    env=dict(PATH="/bin:/usr/bin", CONFIGURATION="Release",
                                             SCRIPT_INPUT_FILE_0=script, DOSETAP_CERT_PINS=pins),
                                    capture_output=True)
            self.assertEqual(result.returncode == 0, pins == pair)
            self.assertIn(expected, result.stdout)

    def test_phone_phase_rejects_missing_flag_pins_and_reintroduced_clients(self):
        with tempfile.TemporaryDirectory() as temp:
            project, _ = release.stage(Path(temp))
            phase = plistlib.loads((project / "project.pbxproj").read_bytes())["objects"]["PINPHASE01"]
            env = dict(PATH="/bin:/usr/bin", CONFIGURATION="Release", SWIFT_ACTIVE_COMPILATION_CONDITIONS=release.FLAG)
            for index, path in enumerate(phase["inputPaths"]):
                env[f"SCRIPT_INPUT_FILE_{index}"] = path.replace("$(SRCROOT)", str(project.parent))

            def passes(**changes):
                return subprocess.run([phase["shellPath"], "-c", phase["shellScript"]],
                                      env={**env, **changes}, capture_output=True).returncode == 0

            self.assertTrue(passes())
            self.assertFalse(passes(SWIFT_ACTIVE_COMPILATION_CONDITIONS=""))
            self.assertFalse(passes(SWIFT_ACTIVE_COMPILATION_CONDITIONS=release.FLAG + " DEBUG"))
            self.assertFalse(passes(DOSETAP_CERT_PINS="unexpected"))
            self.assertFalse(passes(CONFIGURATION="Debug"))
            manifest = Path(temp) / "Package.swift"
            original = manifest.read_text()
            for name in ("APIClient", "CertificatePinning", "DoseTapNearby", ".package("):
                manifest.write_text(original + name)
                self.assertFalse(passes())
            manifest.write_text(original)
            info = project.parent / "DoseTap/Info.plist"
            payload = plistlib.loads(info.read_bytes())
            for key in ("NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription"):
                info.write_bytes(plistlib.dumps({k: v for k, v in payload.items() if k != key}))
                self.assertFalse(passes())
            info.write_bytes(plistlib.dumps({**payload, "NSBonjourServices": ["_dt-report._tcp"]}))
            self.assertFalse(passes())

    def test_store_health_strings_do_not_introduce_write_authorization(self):
        app = release.ROOT / "ios/DoseTap"
        source = plistlib.loads((app / "Info.plist").read_bytes())
        info = release.phone_info(dict(source))
        self.assertIn("does not write", info["NSHealthUpdateUsageDescription"])
        self.assertEqual(info["NSHealthShareUsageDescription"], source["NSHealthShareUsageDescription"])
        with self.assertRaisesRegex(ValueError, "HealthKit access"):
            release.phone_info({**source, "NSHealthUpdateUsageDescription": "Write data"})
        authorization = (app / "HealthKitService.swift").read_text()
        shares = re.findall(r"\btoShare\s*:\s*([^,]+),", authorization)
        self.assertTrue(shares)
        self.assertTrue(all(value.strip() == "[]" for value in shares))

    def test_new_background_capabilities_require_explicit_review(self):
        source = plistlib.loads((release.ROOT / "ios/DoseTap/Info.plist").read_bytes())
        for key in ("UIBackgroundModes", "BGTaskSchedulerPermittedIdentifiers"):
            for replacement in ([], source[key] + ["another"], "processing"):
                with self.subTest(key=key, value=replacement), self.assertRaises(ValueError):
                    release.phone_info({**source, key: replacement})

    def test_private_copy_never_reads_the_ignored_swift_configuration(self):
        original = release.PROJECT / "project.pbxproj"
        before = original.read_bytes()
        with tempfile.TemporaryDirectory() as temp:
            project, _ = release.stage(Path(temp))
            self.assertEqual((project.parent / "DoseTap/Secrets.swift").read_bytes(),
                             (release.ROOT / "ios/DoseTap/Secrets.template.swift").read_bytes())
            self.assertEqual([p.name for p in project.rglob("*.xcscheme")], ["DoseTap.xcscheme"])
            self.assertFalse((Path(temp) / "watchos").exists())
            self.assertEqual(before, original.read_bytes())
            info = plistlib.loads((release.ROOT / "ios/DoseTap/Info.plist").read_bytes())
            del info["BGTaskSchedulerPermittedIdentifiers"], info["UIBackgroundModes"]
            del info["NSLocalNetworkUsageDescription"], info["NSBonjourServices"], info["DOSETAP_CERT_PINS"]
            info["ITSAppUsesNonExemptEncryption"] = False
            info["NSHealthUpdateUsageDescription"] = release.HEALTH_UPDATE_PURPOSE
            for name in release.OMIT_CORE | release.OMIT_APP:
                self.assertFalse(list(Path(temp).rglob(name)))
            self.assertFalse((Path(temp) / "ios/DashboardShared").exists())
            self.assertEqual(plistlib.loads((project.parent / "DoseTap/Info.plist").read_bytes()), info)
            first = release.fingerprint(Path(temp))
            with tempfile.TemporaryDirectory() as other:
                release.stage(Path(other))
                self.assertEqual(first, release.fingerprint(Path(other)))


class PackagingTests(unittest.TestCase):
    def test_signing_checks_revision_and_rejects_staged_unstaged_or_untracked_changes(self):
        with patch.object(release.subprocess, "check_output") as read:
            for change in [b"M  tracked", b" M tracked", b"?? new-input"]:
                read.side_effect = ["rev1", change]
                with self.assertRaisesRegex(ValueError, "clean checkout"):
                    release.signing_revision()
            read.side_effect = ["rev1", b""]
            self.assertEqual(release.signing_revision(), "rev1")
            read.side_effect = ["rev2"]
            with self.assertRaisesRegex(ValueError, "revision changed"):
                release.signing_revision("rev1")

    def test_requires_known_package_graph_and_no_remote_dependency(self):
        source = (release.ROOT / "Package.swift").read_text()
        for changed in (source.replace("APIClient.swift", "NewClient.swift"),
                        source.replace("ios/DashboardShared", "ios/Other"),
                        source.replace("APIClient.swift", "DoseTapNearby.swift"),
                        source.replace("DoseWindowState.swift", "DoseTapNearby.swift"),
                        source.replace("products: [", "dependencies: [.package(url: malicious)], products: [")):
            with self.assertRaises(ValueError):
                release.phone_package(changed)

    def test_public_owner_credit_matches_the_store_record(self):
        key = "NSHumanReadableCopyright"
        release.check_public_credit({key: "Copyright © 2025 Kevin Dial. All rights reserved."})
        for stale in ({}, {key: "Copyright © 2026 DoseTap. All rights reserved."}):
            with self.assertRaisesRegex(ValueError, "copyright"):
                release.check_public_credit(stale)

    def test_label_must_be_the_public_dailymed_record(self):
        url = b"https://dailymed.nlm.nih.gov/dailymed/drugInfo.cfm?setid=1e0ae43a-037f-42af-8e23-a0e51d75abe8"
        with tempfile.TemporaryDirectory() as temp, patch.object(release.subprocess, "check_output", return_value=""):
            executable = Path(temp) / "app"
            for bad in (b"", url[:-1], url + b"&entry=123", url.replace(b"https:", b"http:")):
                executable.write_bytes(bad + b"\0")
                with self.assertRaisesRegex(ValueError, "DailyMed"):
                    release.verify_local_binary(executable, "")
            executable.write_bytes(url + b"\0")
            release.verify_local_binary(executable, "")

    def test_rejects_transport_in_final_binary(self):
        with tempfile.TemporaryDirectory() as temp, patch.object(release.subprocess, "check_output") as read:
            executable = Path(temp) / "app"
            executable.write_bytes(release.PUBLIC_LABEL_URL + b"\0")
            for symbol in ("NSURLSession", "_nw_connection_start", "_connect", "MCNearbyService"):
                read.return_value = symbol
                with self.assertRaises(ValueError):
                    release.verify_local_binary(executable, "")
            read.return_value = ""
            for framework in ("Network", "CloudKit", "MultipeerConnectivity", "WatchKit",
                              "AuthenticationServices", "BackgroundTasks"):
                with self.assertRaises(ValueError):
                    release.verify_local_binary(executable, framework + ".framework")
            for marker in (b"api.dosetap.com", b"--release-artifact-smoke", b"release-artifact-first-ui-v1.txt",
                           b"https://pp.jazzpharma.com/pi/xywav.en.USPI.pdf"):
                executable.write_bytes(marker + b"\0" + release.PUBLIC_LABEL_URL + b"\0")
                with self.assertRaises(ValueError):
                    release.verify_local_binary(executable, "")

    @patch.object(release, "signing_revision", return_value="rev1")
    @patch("sys.stdout", new_callable=io.StringIO)
    @patch.object(release, "check_settings")
    @patch.object(release, "stage", return_value=("project", {"MARKETING_VERSION": "1.2.3"}))
    @patch.object(release.subprocess, "run")
    def test_tagged_preflight_precedes_signing_and_fixture_is_always_unsigned(self, run, stage, settings, log, revisions):
        run.return_value.returncode = 1  # Stop before archive inspection.
        run.return_value.stdout = run.return_value.stderr = ""
        with tempfile.TemporaryDirectory() as temp, patch.dict(os.environ, {}, clear=True):
            path = str(Path(temp) / "signed.xcarchive")
            with patch.object(sys, "argv", ["tool", "archive", path]), self.assertRaisesRegex(ValueError, "archive failed"):
                release.main()
            self.assertEqual(revisions.call_count, 2)
            revisions.assert_called_with("rev1")
            preflight, build = run.call_args_list
            self.assertEqual(preflight.args[0], ["bash", "tools/release_preflight.sh", "v1.2.3", "--iphone-local", release.fingerprint(Path(temp) / "source")])
            self.assertTrue(preflight.kwargs["check"])
            self.assertNotIn("CODE_SIGNING_ALLOWED=NO", build.args[0])
            self.assertNotIn("reviewed", str(build.args[0]))
            self.assertNotIn("DOSETAP_CERT_PINS", str(build.args[0]))
            self.assertFalse(Path(path).exists())
            run.reset_mock()
            with patch.object(sys, "argv", ["tool", "fixture"]), self.assertRaisesRegex(ValueError, "archive failed"):
                release.main()
            run.assert_called_once()
            self.assertIn("CODE_SIGNING_ALLOWED=NO", run.call_args.args[0])
            self.assertNotIn("DOSETAP_CERT_PINS", str(run.call_args.args[0]))

    def test_readback_requires_phone_identity_privacy_pins_and_dependencies(self):
        with tempfile.TemporaryDirectory() as temp:
            archive = Path(temp)
            app = archive / "Products/Applications/DoseTap.app"
            app.mkdir(parents=True)
            (app / "DoseTap").write_bytes(release.PUBLIC_LABEL_URL + b"\0")
            privacy = (release.ROOT / "ios/DoseTap/PrivacyInfo.xcprivacy").read_bytes()
            (app / "PrivacyInfo.xcprivacy").write_bytes(privacy)
            info = dict(CFBundleIdentifier="com.dosetap.ios", CFBundleExecutable="DoseTap",
                        CFBundleSupportedPlatforms=["iPhoneOS"], UIDeviceFamily=[1],
                        CFBundleShortVersionString="1.2.3", CFBundleVersion="99",
                        NSHumanReadableCopyright="Copyright © 2025 Kevin Dial. All rights reserved.",
                        ITSAppUsesNonExemptEncryption=False, NSHealthShareUsageDescription="Read sleep records",
                        NSHealthUpdateUsageDescription=release.HEALTH_UPDATE_PURPOSE)

            def verify(**changes):
                (app / "Info.plist").write_bytes(plistlib.dumps({**info, **changes}))
                release.verify_archive(archive, {"MARKETING_VERSION": "1.2.3", "CURRENT_PROJECT_VERSION": "99"},
                                       signed=False)

            with patch.object(release.subprocess, "check_output", return_value=""), \
                 patch.object(release, "libraries", return_value="/usr/lib/libsqlite3.dylib") as libraries:
                verify()
                for change in (dict(UIDeviceFamily=[1, 2]), dict(CFBundleIdentifier="com.dosetap.staging"),
                               dict(NSHealthShareUsageDescription=""), dict(NSHealthUpdateUsageDescription=""),
                               dict(NSHealthUpdateUsageDescription="Writes health data"),
                               dict(CFBundleVersion="98"), dict(DOSETAP_CERT_PINS=""),
                               dict(NSHumanReadableCopyright="Copyright © 2026 DoseTap. All rights reserved."),
                               dict(ITSAppUsesNonExemptEncryption=True), dict(NSLocalNetworkUsageDescription="test"),
                               dict(NSBonjourServices=[]), dict(NSAppTransportSecurity={}),
                               dict(CFBundleSupportedPlatforms=["iPhoneSimulator"]),
                               dict(UIBackgroundModes=[]), dict(BGTaskSchedulerPermittedIdentifiers=["export"]),
                               dict(UIFileSharingEnabled=True), dict(LSSupportsOpeningDocumentsInPlace=True),
                               dict(UISupportsDocumentBrowser=True), {"UIFileSharingEnabled~iphone": True}):
                    with self.assertRaises(ValueError):
                        verify(**change)
                libraries.return_value = "libsqlite3.dylib WatchConnectivity.framework"
                with self.assertRaises(ValueError):
                    verify()
                libraries.return_value = "libsqlite3.dylib"
                (app / "Watch").mkdir()
                with self.assertRaises(ValueError):
                    verify()
                (app / "Watch").rmdir()
                (app / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps({}))
                with self.assertRaises(ValueError):
                    verify()


if __name__ == "__main__":
    unittest.main()
