#!/usr/bin/env python3
"""Verify a version audit without disclosing the private readiness dashboard to CI."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PROJECT = "ios/DoseTap.xcodeproj/project.pbxproj"
RECEIPT = "readiness-dashboard/version.json"
INDEPENDENT = "independent_blind_audit"
TARGETS = {"DoseTap", "DoseTapStaging", "DoseTapWatch"}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def git(repo, *args):
    return subprocess.run(["git", *args], cwd=repo, capture_output=True,
                          check=True, text=True).stdout.strip()


def version(project):
    # Read actual target configurations. Test targets have their own version numbers.
    raw = subprocess.run(["plutil", "-convert", "json", "-o", "-", "-"],
                         input=project, capture_output=True, text=True, check=True)
    data = json.loads(raw.stdout)
    objects = data["objects"]
    configs = {}
    for target_id in objects[data["rootObject"]]["targets"]:
        target = objects[target_id]
        if target["name"] not in TARGETS:
            continue
        config_list = objects[target["buildConfigurationList"]]
        for item in config_list["buildConfigurations"]:
            configuration = objects[item]
            key = (target["name"], configuration["name"])
            require(key not in configs, "Duplicate target configuration")
            settings = configuration["buildSettings"]
            configs[key] = (settings["MARKETING_VERSION"], settings["CURRENT_PROJECT_VERSION"])
    expected = {(name, mode) for name in TARGETS for mode in ("Debug", "Release")}
    require(set(configs) == expected, "Check the list of shipping targets and configurations")
    require(len(set(configs.values())) == 1, "Shipping versions or builds differ")
    name, build = next(iter(configs.values()))
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", name) and re.fullmatch(r"[1-9][0-9]*", build),
            "Invalid version or build")
    return f"{name}+{build}"


def active_audit(repo, dashboard):
    """Read the same rendered ledger as the owner and verify an independent log entry."""
    key = version((repo / PROJECT).read_text())
    commit = git(repo, "rev-parse", "HEAD")
    tree = git(repo, "rev-parse", "HEAD^{tree}")
    require(not git(repo, "status", "--porcelain"), "Audit a clean commit before exporting")
    history = json.loads((dashboard / "data/history.json").read_text())
    script = (dashboard / "data/data.js").read_text().splitlines()
    assignment = "window.DOSETAP_READINESS_DATA = " + json.dumps(history, indent=2) + ";"
    require(script and script[0].startswith("//") and "\n".join(script[1:]) == assignment,
            "Rendered dashboard differs from audit history")
    entries = [row for row in history["entries"] if row["key"] == key]
    require(len(entries) == 1 and history["latest_key"] == key, "Missing current version audit")
    entry = entries[0]
    require(key == f"{entry['version']}+{entry['build']}" and entry["version_consistent"] is True
            and entry["historical_baseline"] is False and entry["probes"], "Incomplete source audit")
    source = entry["git"]
    require(source["dirty_files"] == 0 and source["tree"] == tree
            and source["sha"] in {commit, git(repo, "rev-parse", "--short", "HEAD")},
            "Dashboard source differs from the clean checkout")
    primary = {row["auditor"] for row in entry["auditors"] if row["mode"] == "primary_code_audit"}
    require(primary and all(name.strip() for name in primary), "Missing primary audit")
    for review in entry["auditors"]:
        if (review["mode"] != INDEPENDENT or not review["auditor"].strip()
                or review["auditor"] in primary or review.get("reviewed_tree") != tree):
            continue
        revision = review["git_sha"]
        require(re.fullmatch("[0-9a-f]{40}", revision)
                and git(repo, "rev-parse", revision + "^{tree}") == tree, "Review source differs")
        git(repo, "merge-base", "--is-ancestor", revision, commit)
        fields = ("auditor", "audited_at", "git_sha", "reviewed_tree", "targets", "domains", "devices")
        if any(row["key"] == key and row["mode"] == INDEPENDENT and
               all(review[field] and review[field] == row.get(field) for field in fields)
               for row in history["review_log"]):
            # The receipt records provenance only. Findings, scores and paths stay private.
            body = json.dumps({field: review[field] for field in fields}, sort_keys=True)
            return {"version": key, "audited_commit": revision, "reviewed_tree": tree,
                    "independent_review_sha256": hashlib.sha256(body.encode()).hexdigest()}
    raise ValueError("No independent review of this source in the version history")


def check_receipt(repo, *, release=False):
    path = repo / RECEIPT
    require(path.is_file() and not path.is_symlink(), "Missing readiness version receipt")
    body = path.read_text()
    receipt = json.loads(body)
    require(isinstance(receipt, dict) and body == json.dumps(receipt, indent=2) + "\n",
            "Regenerate the receipt using the private dashboard")
    require(set(receipt) == {"version", "audited_commit", "reviewed_tree", "independent_review_sha256"},
            "Unexpected receipt fields. Keep private audit data out of git")
    key, commit = receipt["version"], receipt["audited_commit"]
    digest = receipt["independent_review_sha256"]
    require(re.fullmatch("[0-9a-f]{40}", commit) and re.fullmatch("[0-9a-f]{64}", digest)
            and digest != "0" * 64, "Invalid receipt")
    require(key == version((repo / PROJECT).read_text()), "New version or build requires a new audit")
    # A later commit adds the receipt. The gate is per version, not per documentation change.
    git(repo, "merge-base", "--is-ancestor", commit, "HEAD")
    require(git(repo, "rev-parse", commit + "^{tree}") == receipt["reviewed_tree"],
            "Audited tree mismatch")
    require(version(git(repo, "show", f"{commit}:{PROJECT}")) == key,
            "Audited commit does not contain this version")
    if release:
        # Keep normal iteration possible, but do not sign changes the reviewer never saw.
        paths = ("ios", "Package.swift", "Package.resolved", "tools/check_iphone_local.sh",
                 "tools/iphone_release.py", "tools/verify_iphone_distribution.py",
                 "tools/validate_release_pins.sh", ":(exclude)ios/DoseTapTests",
                 ":(exclude)ios/DoseTapUITests")
        changed = git(repo, "diff", "--no-renames", "--name-only", commit, "--", *paths)
        require(not changed, "Release inputs changed since the audit. Review this source and renew the receipt")
    return key


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("check", "audit", "receipt"))
    parser.add_argument("--repo", type=Path, default=ROOT)
    parser.add_argument("--dashboard-dir", type=Path,
                        help="Owner's private dashboard folder, required for audit and receipt")
    parser.add_argument("--release", action="store_true", help="Require reviewed shipping inputs")
    args = parser.parse_args()
    if args.release and args.command != "check":
        parser.error("--release applies to check only")
    if args.command == "check" and args.dashboard_dir:
        parser.error("Use audit to check the full dashboard")
    if args.command == "check":
        print("Version audit receipt verified for", check_receipt(args.repo, release=args.release))
        return
    if not args.dashboard_dir:
        parser.error("Provide --dashboard-dir with the refreshed private dashboard")
    evidence = active_audit(args.repo, args.dashboard_dir)
    print("Verified clean source and independent review for", evidence["version"])
    if args.command == "receipt":
        path = args.repo / RECEIPT
        path.parent.mkdir(parents=True, exist_ok=True)
        require(not path.is_symlink() and not path.parent.is_symlink(), "Expected regular output path")
        path.write_text(json.dumps(evidence, indent=2) + "\n")
        check_receipt(args.repo)
        print("Wrote", RECEIPT)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, TypeError, AttributeError, subprocess.CalledProcessError) as error:
        sys.exit(f"Readiness check failed. Verify the audit, project and full Git history. {error}")
