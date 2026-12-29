#!/usr/bin/env python3
"""Exercise the real project graph and the iPhone archive rejection checks."""
import copy
import io
import os
import plistlib
import subprocess
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import iphone_release as release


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
        for key in ("PINPHASE01", "K01", "D01", "P01", "DB770006", "Q01"):
            self.assertEqual(objects[key], original[key])
        self.assertFalse(any(v["isa"] == "PBXTargetDependency" for v in objects.values()))
        self.assertNotIn(b"DoseTapWatch", plistlib.dumps(self.graph))
        self.assertEqual(settings["TARGETED_DEVICE_FAMILY"], "1")
        self.assertIn("DOSETAP_IPHONE_ONLY", settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"])
        for key, value in original["O02"]["buildSettings"].items():
            if key not in ("TARGETED_DEVICE_FAMILY", "SWIFT_ACTIVE_COMPILATION_CONDITIONS"):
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
        ]:
            with self.subTest(field=field), self.assertRaises(ValueError):
                graph = copy.deepcopy(self.graph)
                graph["objects"][key][field] = value
                release.phone_project(graph)

    def test_copied_xcode_phase_rejects_missing_and_malformed_release_pins(self):
        with tempfile.TemporaryDirectory() as temp:
            project, _ = release.stage(Path(temp))
            graph = plistlib.loads((project / "project.pbxproj").read_bytes())
            phase = graph["objects"][graph["objects"]["H01"]["buildPhases"][0]]
            script = phase["inputPaths"][0].replace("$(SRCROOT)", str(project.parent))
            for pins, expected in (("", b"is required"), ("bad", b"Invalid SPKI pin format"),
                                   (release.FIXTURE, b"validation passed")):
                result = subprocess.run([phase["shellPath"], "-c", phase["shellScript"]], cwd=temp,
                                        env=dict(PATH="/bin:/usr/bin", CONFIGURATION="Release",
                                                 SCRIPT_INPUT_FILE_0=script, DOSETAP_CERT_PINS=pins),
                                        capture_output=True)
                self.assertEqual(result.returncode == 0, pins == release.FIXTURE)
                self.assertIn(expected, result.stdout)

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

    def test_release_rejects_missing_invalid_and_test_pins(self):
        for pins in ("", "bad", release.FIXTURE, ",".join(reversed(release.FIXTURE.split(",")))):
            with self.subTest(pins_present=bool(pins)), self.assertRaises(ValueError):
                release.check_pins(pins, signed=True)

    @patch.object(release, "signing_revision", return_value="rev1")
    @patch("sys.stdout", new_callable=io.StringIO)
    @patch.object(release, "check_settings")
    @patch.object(release, "stage", return_value=("project", {"MARKETING_VERSION": "1.2.3"}))
    @patch.object(release, "check_pins")
    @patch.object(release.subprocess, "run")
    def test_tagged_preflight_precedes_signing_and_fixture_is_always_unsigned(self, run, pins, stage, settings, log, revisions):
        run.return_value.returncode = 1  # Stop before archive inspection.
        run.return_value.stdout = run.return_value.stderr = ""
        with tempfile.TemporaryDirectory() as temp, patch.dict(os.environ, {"DOSETAP_CERT_PINS": "reviewed"}):
            path = str(Path(temp) / "signed.xcarchive")
            with patch.object(sys, "argv", ["tool", "archive", path]), self.assertRaisesRegex(ValueError, "archive failed"):
                release.main()
            self.assertEqual(revisions.call_count, 2)
            revisions.assert_called_with("rev1")
            preflight, build = run.call_args_list
            self.assertEqual(preflight.args[0], ["bash", "tools/release_preflight.sh", "v1.2.3"])
            self.assertTrue(preflight.kwargs["check"])
            self.assertNotIn("CODE_SIGNING_ALLOWED=NO", build.args[0])
            self.assertNotIn("reviewed", str(build.args[0]))
            self.assertEqual(build.kwargs["env"]["DOSETAP_REVIEWED_PINS"], "reviewed")
            self.assertFalse(Path(path).exists())
            run.reset_mock()
            with patch.object(sys, "argv", ["tool", "fixture"]), self.assertRaisesRegex(ValueError, "archive failed"):
                release.main()
            run.assert_called_once()
            self.assertIn("CODE_SIGNING_ALLOWED=NO", run.call_args.args[0])
            self.assertEqual(run.call_args.kwargs["env"]["DOSETAP_REVIEWED_PINS"], release.FIXTURE)
            self.assertNotIn("DOSETAP_CERT_PINS", run.call_args.kwargs["env"])

    def test_readback_requires_phone_identity_privacy_pins_and_dependencies(self):
        with tempfile.TemporaryDirectory() as temp:
            archive = Path(temp)
            app = archive / "Products/Applications/DoseTap.app"
            app.mkdir(parents=True)
            (app / "DoseTap").touch()
            privacy = (release.ROOT / "ios/DoseTap/PrivacyInfo.xcprivacy").read_bytes()
            (app / "PrivacyInfo.xcprivacy").write_bytes(privacy)
            info = dict(CFBundleIdentifier="com.dosetap.ios", CFBundleExecutable="DoseTap",
                        CFBundleSupportedPlatforms=["iPhoneOS"], UIDeviceFamily=[1],
                        CFBundleShortVersionString="1.2.3", CFBundleVersion="99",
                        DOSETAP_CERT_PINS=release.FIXTURE)

            def verify(**changes):
                (app / "Info.plist").write_bytes(plistlib.dumps({**info, **changes}))
                release.verify_archive(archive, {"MARKETING_VERSION": "1.2.3", "CURRENT_PROJECT_VERSION": "99"},
                                       release.FIXTURE, signed=False)

            with patch.object(release, "libraries", return_value="/usr/lib/libsqlite3.dylib") as libraries:
                verify()
                for change in (dict(UIDeviceFamily=[1, 2]), dict(CFBundleIdentifier="com.dosetap.staging"),
                               dict(CFBundleVersion="98"), dict(DOSETAP_CERT_PINS=""),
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
