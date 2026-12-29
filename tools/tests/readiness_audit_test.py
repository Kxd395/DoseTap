"""Receipt tests use a disposable project and fictional private findings."""
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import readiness_audit as audit


def project(version="1.2.3", build="7"):
    objects = {"root": {"targets": sorted(audit.TARGETS) + ["DoseTapTests"]}}
    for target in objects["root"]["targets"]:
        objects[target] = {"name": target, "buildConfigurationList": target + "-list"}
        configs = []
        objects[target + "-list"] = {"buildConfigurations": configs}
        for name in ("Debug", "Release"):
            configs.append(target + name)
            objects[configs[-1]] = {"name": name, "buildSettings": {
                "MARKETING_VERSION": version if target in audit.TARGETS else "0.0.1",
                "CURRENT_PROJECT_VERSION": build,
            }}
    return json.dumps({"rootObject": "root", "objects": objects})


class ReceiptTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.repo = Path(directory.name) / "repo"
        self.project = self.repo / audit.PROJECT
        self.project.parent.mkdir(parents=True)
        self.project.write_text(project())
        self.receipt = self.repo / audit.RECEIPT
        self.receipt.parent.mkdir()
        self.dashboard = Path(directory.name) / "private"
        (self.dashboard / "data").mkdir(parents=True)
        audit.git(self.repo, "init", "-q")
        self.commit("version")
        sha = audit.git(self.repo, "rev-parse", "HEAD")
        tree = audit.git(self.repo, "rev-parse", "HEAD^{tree}")
        self.review = dict(mode=audit.INDEPENDENT, auditor="second", git_sha=sha,
                           reviewed_tree=tree, audited_at="2026-01-02T00:00:00Z",
                           domains=["private finding"], devices=["phone"], targets={"solo": 8})
        self.entry = dict(key="1.2.3+7", version="1.2.3", build=7, version_consistent=True,
                          historical_baseline=False, probes=["source"],
                          git=dict(sha=sha, tree=tree, dirty_files=0),
                          auditors=[dict(mode="primary_code_audit", auditor="primary"), self.review])
        self.history = dict(latest_key=self.entry["key"], entries=[self.entry],
                            review_log=[dict(key=self.entry["key"], **self.review)])

    def commit(self, message):
        audit.git(self.repo, "add", ".")
        audit.git(self.repo, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                  "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "-qm", message)

    def save_receipt(self, receipt):
        self.receipt.write_text(json.dumps(receipt, indent=2) + "\n")

    def export(self):
        body = json.dumps(self.history, indent=2)
        (self.dashboard / "data/history.json").write_text(body)
        (self.dashboard / "data/data.js").write_text("// local\nwindow.DOSETAP_READINESS_DATA = " + body + ";\n")
        receipt = audit.active_audit(self.repo, self.dashboard)
        self.save_receipt(receipt)
        return receipt

    def test_private_content_stays_local_and_follow_up_commits_work(self):
        self.export()
        self.assertNotIn("private finding", self.receipt.read_text())
        self.assertNotIn("second", self.receipt.read_text())
        self.commit("add audit receipt")
        self.assertEqual(audit.check_receipt(self.repo), "1.2.3+7")

    def test_release_rejects_unreviewed_inputs_even_at_the_same_version(self):
        self.export()
        self.commit("add audit receipt")
        (self.repo / "README.md").write_text("Documentation only")
        self.commit("clarify notes")
        self.assertEqual(audit.check_receipt(self.repo, release=True), "1.2.3+7")
        app = self.repo / "ios/DoseTap"
        app.mkdir()
        (app / "PrivacyInfo.xcprivacy").write_text("revised declaration")
        self.commit("change app without a version bump")
        self.assertEqual(audit.check_receipt(self.repo), "1.2.3+7")
        with self.assertRaisesRegex(ValueError, "Release inputs changed"):
            audit.check_receipt(self.repo, release=True)

    def test_marketing_version_and_build_changes_require_new_audit(self):
        receipt = self.export()
        for version, build in [("1.2.4", "7"), ("1.2.3", "8")]:
            with self.subTest(version=version, build=build):
                self.project.write_text(project(version, build))
                with self.assertRaises(ValueError):
                    audit.check_receipt(self.repo)
                self.save_receipt(dict(receipt, version=f"{version}+{build}"))
                with self.assertRaisesRegex(ValueError, "Audited commit"):
                    audit.check_receipt(self.repo)
                self.save_receipt(receipt)

    def test_changed_tree_or_unsanitized_receipt(self):
        receipt = self.export()
        for change in [{"reviewed_tree": "0" * 40}, {"private": ["notes"]},
                       {"audited_commit": "HEAD"}, {"independent_review_sha256": ""}]:
            self.save_receipt(dict(receipt, **change))
            with self.assertRaises(ValueError):
                audit.check_receipt(self.repo)

    def test_duplicate_keys_cannot_hide_private_content(self):
        self.export()
        body = self.receipt.read_text()
        self.receipt.write_text(body.replace("{", '{"version": "private",', 1))
        with self.assertRaises(ValueError):
            audit.check_receipt(self.repo)

    def test_required_review_and_source_must_refer_to_the_same_build(self):
        self.history["review_log"][0]["key"] = "1.2.3+4"
        with self.assertRaisesRegex(ValueError, "independent review"):
            self.export()
        self.history["latest_key"] = "1.2.3+8"
        with self.assertRaisesRegex(ValueError, "current version"):
            self.export()

    def test_divergent_target_fails(self):
        data = json.loads(project())
        data["objects"]["DoseTapWatchRelease"]["buildSettings"]["CURRENT_PROJECT_VERSION"] = "8"
        with self.assertRaisesRegex(ValueError, "differ"):
            audit.version(json.dumps(data))

    def test_stale_or_missing_independent_review(self):
        for field, value in [("reviewed_tree", "1" * 40), ("auditor", "primary"),
                             ("mode", "primary_code_audit")]:
            old = self.review[field]
            self.review[field] = value
            with self.assertRaisesRegex(ValueError, "independent review"):
                self.export()
            self.review[field] = old
        self.history["review_log"].clear()
        with self.assertRaisesRegex(ValueError, "independent review"):
            self.export()

    def test_clean_snapshot_and_source_required(self):
        self.entry["git"]["dirty_files"] = 1
        with self.assertRaisesRegex(ValueError, "Dashboard source"):
            self.export()
        self.entry["git"]["dirty_files"] = 0
        (self.repo / "unsaved").touch()
        with self.assertRaisesRegex(ValueError, "clean commit"):
            self.export()

    def test_dashboard_must_match_the_json(self):
        self.export()
        self.receipt.unlink()
        (self.dashboard / "data/data.js").write_text("window.DOSETAP_READINESS_DATA = {};")
        with self.assertRaisesRegex(ValueError, "Rendered dashboard"):
            audit.active_audit(self.repo, self.dashboard)


if __name__ == "__main__":
    unittest.main()
