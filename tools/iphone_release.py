#!/usr/bin/env python3
"""Make an isolated iPhone Release archive. See tools/iphone_release.md."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "ios/DoseTap.xcodeproj"
SCHEME = "xcshareddata/xcschemes/DoseTap.xcscheme"
VALIDATOR = "tools/validate_release_pins.sh"
FLAG = "DOSETAP_IPHONE_ONLY"
BUNDLE_ID = "com.dosetap.ios"
# Same unsigned-only pair as .github/workflows/ci-watch.yml.
FIXTURE = ",".join("sha256/" + c * 43 + "=" for c in "AB")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_project():
    return plistlib.loads(subprocess.check_output(
        ["plutil", "-convert", "xml1", "-o", "-", PROJECT / "project.pbxproj"]))


def phone_project(graph):
    """Restrict the product graph, preserving app storage, signing and package inputs."""
    objects = graph["objects"]
    root = objects[graph["rootObject"]]
    targets = {objects[t]["name"]: t for t in root["targets"]}
    app_id, watch_id = targets["DoseTap"], targets["DoseTapWatch"]
    app, watch = objects[app_id], objects[watch_id]
    require([objects[d]["target"] for d in app["dependencies"]] == [watch_id],
            "Review changed DoseTap target dependencies")
    phases = [objects[p] for p in app["buildPhases"]]
    require([p["isa"] for p in phases] == [
        "PBXShellScriptBuildPhase", "PBXSourcesBuildPhase", "PBXFrameworksBuildPhase",
        "PBXResourcesBuildPhase", "PBXCopyFilesBuildPhase"], "Review changed DoseTap phases")
    pin, sources, _, resources, embed = phases
    require(pin["inputPaths"] == ["$(SRCROOT)/../" + VALIDATOR]
            and pin["alwaysOutOfDate"] == "1"
            and 'CONFIGURATION=Release /bin/bash "$SCRIPT_INPUT_FILE_0"' in pin["shellScript"],
            "Expected Release pin phase")
    require("PrivacyInfo.xcprivacy" in [objects[objects[f]["fileRef"]]["path"] for f in resources["files"]],
            "Missing phone privacy resource")
    require(embed["name"] == "Embed Watch Content" and embed["dstPath"] == "$(CONTENTS_FOLDER_PATH)/Watch"
            and [objects[f]["fileRef"] for f in embed["files"]] == [watch["productReference"]],
            "Review changed Watch embedding")
    app["dependencies"] = []
    app["buildPhases"].pop()
    root["targets"] = [app_id]
    attributes = root["attributes"]["TargetAttributes"]
    root["attributes"]["TargetAttributes"] = {app_id: attributes[app_id]}
    objects[root["productRefGroup"]]["children"] = [app["productReference"]]
    main = objects[root["mainGroup"]]
    main["children"] = [i for i in main["children"] if objects[i].get("path") not in
                        ("DoseTapTests", "DoseTapUITests", "../watchos/DoseTapWatch")]

    # Keep Watch receipt persistence for upgrades, omit the live transport and router.
    excluded = {i for i, obj in objects.items() if obj.get("path") == "DoseActionCoordinator+Watch.swift"}
    for key, obj in objects.items():
        if obj["isa"] == "PBXGroup" and obj.get("path") == "Watch":
            excluded.add(key)
            excluded.update(obj["children"])
    require(any(objects[i].get("path") == "WatchConnectivityBridge.swift" for i in excluded),
            "Review changed Watch source membership")
    sources["files"] = [i for i in sources["files"] if objects[i]["fileRef"] not in excluded]

    for obj in objects.values():
        if obj["isa"] == "PBXGroup":
            obj["children"] = [i for i in obj["children"] if i not in excluded]

    configs = objects[app["buildConfigurationList"]]["buildConfigurations"]
    settings = {objects[c]["name"]: objects[c]["buildSettings"] for c in configs}
    for config in settings.values():
        config["TARGETED_DEVICE_FAMILY"] = "1"
        config["SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD"] = "NO"
        config["SUPPORTS_XR_DESIGNED_FOR_IPHONE_IPAD"] = "NO"
        existing = config.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "$(inherited)")
        config["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = existing + " " + FLAG

    # Eliminate unreachable targets, dependencies, proxies and build files.
    reachable = {}

    def visit(value):
        if isinstance(value, str) and value in objects and value not in reachable:
            reachable[value] = objects[value]
            visit(objects[value])
        elif isinstance(value, (dict, list)):
            for child in value.values() if isinstance(value, dict) else value:
                visit(child)

    visit(graph["rootObject"])
    graph["objects"] = reachable
    require(watch_id not in reachable and watch["productReference"] not in reachable,
            "Watch target or product remains reachable")
    return settings["Release"]


def check_file_access(info):
    for key, value in info.items():
        base = re.split(r"[-~]", key, maxsplit=1)[0]
        require(base not in ("UIBackgroundModes", "BGTaskSchedulerPermittedIdentifiers"),
                f"Unexpected background declaration {key}")
        if base in ("UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace", "UISupportsDocumentBrowser"):
            require(value is False, f"Unexpected broad Files access via {key}")


def phone_info(info):
    require(info.pop("BGTaskSchedulerPermittedIdentifiers", None) == ["$(PRODUCT_BUNDLE_IDENTIFIER).export.scheduled"]
            and info.pop("UIBackgroundModes", None) == ["processing"], "Review changed scheduled export declarations")
    check_file_access(info)
    return info


def stage(directory):
    # Take the working copies of tracked build inputs only. Never copy local credentials.
    paths = subprocess.check_output(["git", "ls-files", "-z", "--", "Package.swift", "Tests",
                                     "ios/Core", "ios/DashboardShared", "ios/DoseTap", VALIDATOR], cwd=ROOT)
    for path in os.fsdecode(paths).split("\0"):
        if not path:
            continue
        require(path != "ios/DoseTap/Secrets.swift" and not (ROOT / path).is_symlink(),
                "Unexpected tracked credential file or symlink")
        out = directory / path
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / path, out)
    app = directory / "ios/DoseTap"
    shutil.copyfile(app / "Secrets.template.swift", app / "Secrets.swift")
    info = app / "Info.plist"
    info.write_bytes(plistlib.dumps(phone_info(plistlib.loads(info.read_bytes()))))
    graph = read_project()
    settings = phone_project(graph)
    project = directory / "ios/DoseTap.xcodeproj"
    (project / SCHEME).parent.mkdir(parents=True)
    (project / "project.pbxproj").write_bytes(plistlib.dumps(graph))
    scheme = ET.parse(PROJECT / SCHEME)
    scheme.getroot().remove(scheme.find("TestAction"))
    require(all(ref.get("BlueprintName") == "DoseTap" for ref in scheme.iter("BuildableReference"))
            and scheme.find("ArchiveAction").get("buildConfiguration") == "Release",
            "Unexpected scheme targets or configuration")
    scheme.write(project / SCHEME, encoding="utf-8", xml_declaration=True)
    return project, settings


def fingerprint(source):
    digest = hashlib.sha256()
    for path in sorted(source.rglob("*")):
        if path.is_file():
            digest.update(os.fsencode(path.relative_to(source)) + b"\0")
            digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def check_pins(pins, signed):
    values = {p.strip() for p in pins.split(",") if p.strip()}
    require(not signed or not values.intersection(FIXTURE.split(",")), "Refusing CI pins for signing")
    result = subprocess.run(["bash", VALIDATOR], cwd=ROOT, capture_output=True,
                            env=dict(os.environ, CONFIGURATION="Release", DOSETAP_CERT_PINS=pins))
    require(result.returncode == 0 and "\n" not in pins and "\r" not in pins
            and all(re.fullmatch(r"sha256/[A-Za-z0-9+/]{43}=", pin) for pin in values),
            "Release pin validation failed. Supply reviewed DOSETAP_CERT_PINS.")
    return values


def libraries(binary):
    return subprocess.check_output(["otool", "-L", binary], text=True)


def verify_archive(archive, settings, pins, signed):
    app = archive / "Products/Applications/DoseTap.app"
    require(list((archive / "Products").rglob("*.app")) == [app]
            and not (app / "Watch").exists() and not list(archive.glob("WatchKitSupport*"))
            and not list(app.rglob("*.appex")),
            "Unexpected nested app or Watch content")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    check_file_access(info)
    for key, expected in {
        "CFBundleIdentifier": BUNDLE_ID, "CFBundleExecutable": "DoseTap",
        "CFBundleSupportedPlatforms": ["iPhoneOS"], "UIDeviceFamily": [1],
        "CFBundleShortVersionString": settings["MARKETING_VERSION"],
        "CFBundleVersion": settings["CURRENT_PROJECT_VERSION"],
    }.items():
        require(info.get(key) == expected, f"Unexpected archived {key}")
    require(check_pins(info.get("DOSETAP_CERT_PINS", ""), signed) == check_pins(pins, signed),
            "Archived pins differ from input")
    manifest = "PrivacyInfo.xcprivacy"
    require(plistlib.loads((app / manifest).read_bytes()) ==
            plistlib.loads((ROOT / "ios/DoseTap" / manifest).read_bytes()), "Phone privacy manifest differs")
    links = libraries(app / "DoseTap")
    require("libsqlite3" in links and "WatchConnectivity.framework" not in links
            and "WatchKit.framework" not in links, "Unexpected SQLite or Watch linkage")
    if signed:
        subprocess.run(["codesign", "--verify", "--strict", app], check=True)
        entitlements = plistlib.loads(subprocess.check_output(
            ["codesign", "--display", "--entitlements", "-", "--xml", app]))
        local = plistlib.loads((ROOT / "ios" / settings["CODE_SIGN_ENTITLEMENTS"]).read_bytes())
        require(entitlements.get("com.apple.developer.team-identifier") == settings["DEVELOPMENT_TEAM"]
                and entitlements.get("application-identifier", "").endswith("." + BUNDLE_ID)
                and all(entitlements.get(k) == v for k, v in local.items())
                and not any("icloud" in k.lower() for k in entitlements), "Unexpected signed entitlements")
    return hashlib.sha256((app / "DoseTap").read_bytes()).hexdigest()


def check_settings(command, expected):
    data = json.loads(subprocess.check_output(command + ["-showBuildSettings", "-json"]))
    require([entry["target"] for entry in data] == ["DoseTap"], "Unexpected build targets")
    actual = data[0]["buildSettings"]
    checks = dict(CONFIGURATION="Release", PLATFORM_NAME="iphoneos", TARGETED_DEVICE_FAMILY="1",
                  INFOPLIST_FILE="DoseTap/Info.plist",
                  PRODUCT_BUNDLE_IDENTIFIER=BUNDLE_ID, CODE_SIGN_ENTITLEMENTS="DoseTap/DoseTap.Local.entitlements",
                  INFOPLIST_KEY_DoseTapCloudSyncEnabled="NO", CODE_SIGN_STYLE="Automatic",
                  SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD="NO", SUPPORTS_XR_DESIGNED_FOR_IPHONE_IPAD="NO",
                  CODE_SIGNING_ALLOWED="YES", CODE_SIGNING_REQUIRED="YES")
    for key in ("MARKETING_VERSION", "CURRENT_PROJECT_VERSION", "DEVELOPMENT_TEAM", "IPHONEOS_DEPLOYMENT_TARGET"):
        checks[key] = expected[key]
    for key, value in checks.items():
        require(actual.get(key) == value, f"Unexpected Xcode setting {key}")
    flags = actual["SWIFT_ACTIVE_COMPILATION_CONDITIONS"].split()
    require(FLAG in flags and "DEBUG" not in flags, "Unexpected Swift compilation conditions")
    print(f"DoseTap {actual['MARKETING_VERSION']} ({actual['CURRENT_PROJECT_VERSION']}) {BUNDLE_ID} "
          f"Release | iphoneos | family 1 | {FLAG} | local entitlements", flush=True)


def signing_revision(expected=None):
    revision = subprocess.check_output(["git", "rev-parse", "--verify", "HEAD"], cwd=ROOT, text=True).strip()
    require(expected is None or revision == expected, "The revision changed during archive creation")
    status = subprocess.check_output(["git", "status", "--porcelain=v1", "--untracked-files=normal"], cwd=ROOT)
    require(not status, "Signing requires a clean checkout with all release inputs committed")
    return revision


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    modes.add_parser("settings", help="Inspect the generated project with Xcode")
    modes.add_parser("fixture", help="Verify and discard an unsigned archive using only CI test pins")
    modes.add_parser("archive", help="Run tagged preflight and sign").add_argument("output", type=Path)
    args = parser.parse_args()
    signed = args.mode == "archive"
    require(not os.environ.get("XCODE_XCCONFIG_FILE"), "Remove the external Xcode settings override")
    pins = os.environ.get("DOSETAP_CERT_PINS", "") if signed else FIXTURE
    if signed:
        require(args.output.suffix == ".xcarchive" and not os.path.lexists(args.output),
                "Choose a new .xcarchive path")
        revision = signing_revision()
        print("Signing source revision", revision, flush=True)
    if args.mode != "settings":
        check_pins(pins, signed)
    with tempfile.TemporaryDirectory(prefix="dosetap-iphone-") as temp:
        run = Path(temp)
        project, settings = stage(run / "source")
        source_hash = fingerprint(run / "source")
        print("Staged input SHA-256", source_hash, flush=True)
        command = ["xcodebuild", "-project", project, "-scheme", "DoseTap", "-configuration", "Release",
                   "-destination", "generic/platform=iOS", "-derivedDataPath", run / "DerivedData"]
        check_settings(command, settings)
        if args.mode == "settings":
            return
        if signed:
            subprocess.run(["bash", "tools/release_preflight.sh", "v" + settings["MARKETING_VERSION"]],
                           cwd=ROOT, check=True, capture_output=True)
            signing_revision(revision)
            stage(run / "recheck")
            require(fingerprint(run / "recheck") == source_hash, "Inputs changed during tagged preflight")
        else:
            command += ["-jobs", "2", "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY="]
        archive = run / "DoseTap.xcarchive"
        env = dict(os.environ, DOSETAP_REVIEWED_PINS=pins)
        env.pop("DOSETAP_CERT_PINS", None)
        result = subprocess.run(command + ["archive", "-quiet", "-archivePath", archive,
                                           "DOSETAP_CERT_PINS=$(DOSETAP_REVIEWED_PINS)"],
                                env=env, capture_output=True, text=True)
        if result.returncode:
            for line in (result.stdout + result.stderr).splitlines():
                if "error: " in line and "DOSETAP_CERT_PINS" not in line and "sha256/" not in line:
                    print(line.replace(pins, "[redacted]"), file=sys.stderr)
            raise ValueError("Xcode archive failed")
        digest = verify_archive(archive, settings, pins, signed)
        print(f"iPhone family 1, no Watch, scheduled export or Files sharing, SQLite, privacy and pins verified. SHA-256 {digest}")
        if signed:
            signing_revision(revision)
            require(not os.path.lexists(args.output), "Output already exists")
            shutil.move(archive, args.output)
            print(f"Signed iPhone archive verified at {args.output}")
        else:
            print("Unsigned iPhone CI fixture verified and discarded. Unsuitable for distribution.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"ERROR: {error}")
