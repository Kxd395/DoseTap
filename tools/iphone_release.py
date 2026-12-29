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
PUBLIC_LABEL_URL = b"https://dailymed.nlm.nih.gov/dailymed/drugInfo.cfm?setid=1e0ae43a-037f-42af-8e23-a0e51d75abe8"
HEALTH_UPDATE_PURPOSE = ("DoseTap reads sleep and overnight measurements you choose to share to show them "
                         "alongside your diary. It does not write to Apple Health.")
LOCAL_SCRIPT = "tools/check_iphone_local.sh"
OMIT_CORE = {"APIClient.swift", "CertificatePinning.swift"}
OMIT_APP = {"DashboardTransferView.swift", "DashboardPublisherIdentity.swift"}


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
    pin, sources, frameworks, resources, embed = phases
    require(pin["inputPaths"] == ["$(SRCROOT)/../" + VALIDATOR]
            and pin["alwaysOutOfDate"] == "1"
            and 'CONFIGURATION=Release /bin/bash "$SCRIPT_INPUT_FILE_0"' in pin["shellScript"],
            "Expected Release pin phase")
    require("PrivacyInfo.xcprivacy" in [objects[objects[f]["fileRef"]]["path"] for f in resources["files"]],
            "Missing phone privacy resource")
    require(embed["name"] == "Embed Watch Content" and embed["dstPath"] == "$(CONTENTS_FOLDER_PATH)/Watch"
            and [objects[f]["fileRef"] for f in embed["files"]] == [watch["productReference"]],
            "Review changed Watch embedding")
    # Only this isolated product has no server or peer client. The normal
    # project and its pin gate must remain intact for network-enabled builds.
    deps = app["packageProductDependencies"]
    require([objects[i]["productName"] for i in deps] == ["DoseCore", "DoseTapNearby"]
            and [objects[f].get("productRef") for f in frameworks["files"]] == deps,
            "Review changed phone frameworks and packages")
    app["packageProductDependencies"] = deps[:1]
    frameworks["files"] = frameworks["files"][:1]
    pin.update(name="Verify local-only iPhone inputs",
               inputPaths=["$(SRCROOT)/../" + LOCAL_SCRIPT, "$(SRCROOT)/../Package.swift",
                           "$(SRCROOT)/DoseTap/Info.plist"],
               shellScript='/bin/bash "$SCRIPT_INPUT_FILE_0"\n')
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
    peers = {objects[i]["fileRef"] for i in sources["files"]
             if Path(objects[objects[i]["fileRef"]]["path"]).name in OMIT_APP}
    require(len(peers) == len(OMIT_APP), "Review changed transfer sources")
    excluded.update(peers)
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
        require(config.pop("INFOPLIST_KEY_DOSETAP_CERT_PINS", None) == "$(DOSETAP_CERT_PINS)",
                "Review changed pin configuration")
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
    require(b"DoseTapNearby" not in plistlib.dumps(reachable),
            "Unexpected Nearby package dependency")
    return settings["Release"]


def check_file_access(info):
    require(str(info.get("NSHealthShareUsageDescription") or "").strip()
            and info.get("NSHealthUpdateUsageDescription") == HEALTH_UPDATE_PURPOSE,
            "Review HealthKit permission descriptions for the read-only iPhone edition")
    for key, value in info.items():
        base = re.split(r"[-~]", key, maxsplit=1)[0]
        require(base not in ("UIBackgroundModes", "BGTaskSchedulerPermittedIdentifiers",
                             "NSLocalNetworkUsageDescription", "NSBonjourServices", "DOSETAP_CERT_PINS",
                             "NSAppTransportSecurity"),
                f"Unexpected capability {key}")
        if base in ("UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace", "UISupportsDocumentBrowser"):
            require(value is False, f"Unexpected broad Files access via {key}")


def phone_info(info):
    require(info.pop("BGTaskSchedulerPermittedIdentifiers", None) == ["$(PRODUCT_BUNDLE_IDENTIFIER).export.scheduled"]
            and info.pop("UIBackgroundModes", None) == ["processing"], "Review changed scheduled export declarations")
    require(info.pop("NSBonjourServices", None) == ["_dt-report._tcp"]
            and info.pop("NSLocalNetworkUsageDescription", None) ==
            "Connect to your paired iPad to share a read-only DoseTap report."
            and info.pop("DOSETAP_CERT_PINS", None) == "$(DOSETAP_CERT_PINS)",
            "Review changed server or peer configuration")
    require("ITSAppUsesNonExemptEncryption" not in info, "Review changed encryption declaration")
    info["ITSAppUsesNonExemptEncryption"] = False
    # App Store validation 90683 requires this key for the HealthKit API in
    # this archive. A purpose string does not add write types or request access.
    require("NSHealthUpdateUsageDescription" not in info, "Review changes to HealthKit access")
    info["NSHealthUpdateUsageDescription"] = HEALTH_UPDATE_PURPOSE
    check_file_access(info)
    return info


def phone_package(manifest):
    """Derive one library from the existing explicit source list. No remote dependencies."""
    marker = '        .testTarget(\n            name: "DoseCoreTests",'
    require(manifest.count(marker) == 1, "Review changed package boundary")
    package = manifest.split(marker)[0]
    require(package.endswith("        ),\n"), "Unexpected DoseCore target ending")
    package = package[:-2] + "\n    ]\n)\n"
    # Only the three exact reviewed declarations may be removed. Additional
    # source, linkage or dependency changes must fail rather than be stripped.
    for line in (
        '        .library(name: "DoseTapNearby", targets: ["DoseTapNearby"])',
        '        .target(name: "DoseTapNearby", path: "ios/DashboardShared"),',
        '        .testTarget(name: "DoseTapNearbyTests", dependencies: ["DoseTapNearby"], path: "Tests/DoseTapNearbyTests"),',
    ):
        require(package.count("\n" + line + "\n") == 1, "Review changed Nearby products")
        package = package.replace("\n" + line + "\n", "\n")
    require("DoseTapNearby" not in package and "ios/DashboardShared" not in package,
            "Unexpected Nearby input")
    for name in OMIT_CORE:
        entry = f'                "{name}",\n'
        require(package.count(entry) == 1, "Review changed DoseCore network inputs")
        package = package.replace(entry, "")
    require(package.count(".target(") == 1 and package.count(".library(") == 1
            and ".package(" not in package and "dependencies:" not in package
            and ".plugin(" not in package and ".binaryTarget(" not in package,
            "Unexpected iPhone package dependency")
    return package


def stage(directory):
    # Take the working copies of tracked build inputs only. Never copy local credentials.
    paths = subprocess.check_output(["git", "ls-files", "-z", "--", "Package.swift", "ios/Core",
                                     "ios/DoseTap", LOCAL_SCRIPT], cwd=ROOT)
    for path in os.fsdecode(paths).split("\0"):
        if not path or Path(path).name in OMIT_CORE | OMIT_APP:
            continue
        require(path != "ios/DoseTap/Secrets.swift" and not (ROOT / path).is_symlink(),
                "Unexpected tracked credential file or symlink")
        out = directory / path
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / path, out)
    manifest = directory / "Package.swift"
    manifest.write_text(phone_package(manifest.read_text()))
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


def check_public_credit(info):
    require(info.get("NSHumanReadableCopyright") == "Copyright © 2025 Kevin Dial. All rights reserved.",
            "App copyright does not match the approved App Store credit")


def verify_local_binary(binary, links):
    # Check actual linked frameworks, imported functions/classes and known
    # client endpoints even if a manifest or compile condition changes.
    imports = subprocess.check_output(["nm", "-u", binary], text=True)
    for term in ("WatchConnectivity.framework", "WatchKit.framework", "CloudKit.framework",
                 "MultipeerConnectivity.framework", "Network.framework", "CFNetwork.framework",
                 "AuthenticationServices.framework", "BackgroundTasks.framework",
                 "NSURLSession", "NSURLConnection", "NWConnection", "_nw_connection_",
                 "_CFHTTP", "_connect", "_socket", "_getaddrinfo", "MCNearbyService", "WKWebView"):
        require(term not in links + imports, f"Unexpected network or companion dependency: {term}")
    image = binary.read_bytes()
    for marker in (b"--release-artifact-smoke", b"release-artifact-first-ui-v1.txt"):
        require(marker not in image, "Unexpected simulator smoke marker in device executable")
    for endpoint in (b"api.dosetap.com", b"auth.dosetap.com", b"api.prod.whoop.com", b"_dt-report._tcp",
                     b"pp.jazzpharma.com"):
        require(endpoint not in image, f"Unexpected executable endpoint: {endpoint.decode()}")
    # The Swift literal must end here. Reject a different label or an appended query.
    require(PUBLIC_LABEL_URL + b"\0" in image, "Missing the approved DailyMed label URL")


def libraries(binary):
    return subprocess.check_output(["otool", "-L", binary], text=True)


def verify_archive(archive, settings, signed):
    app = archive / "Products/Applications/DoseTap.app"
    require(list((archive / "Products").rglob("*.app")) == [app]
            and not list(archive.glob("WatchKitSupport*")), "Unexpected archive products")
    return verify_application(app, settings, signed)


def verify_application(app, settings, signed):
    require(not (app / "Watch").exists() and not list(app.rglob("*.app"))
            and not list(app.rglob("*.appex")) and not list(app.rglob("*.framework"))
            and not list(app.rglob("*.dylib")),
            "Unexpected nested app or Watch content")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    check_file_access(info)
    check_public_credit(info)
    for key, expected in {
        "CFBundleIdentifier": BUNDLE_ID, "CFBundleExecutable": "DoseTap",
        "CFBundleSupportedPlatforms": ["iPhoneOS"], "UIDeviceFamily": [1],
        "CFBundleShortVersionString": settings["MARKETING_VERSION"],
        "CFBundleVersion": settings["CURRENT_PROJECT_VERSION"],
    }.items():
        require(info.get(key) == expected, f"Unexpected archived {key}")
    require(info.get("ITSAppUsesNonExemptEncryption") is False,
            "Missing or changed encryption declaration")
    manifest = "PrivacyInfo.xcprivacy"
    require(plistlib.loads((app / manifest).read_bytes()) ==
            plistlib.loads((ROOT / "ios/DoseTap" / manifest).read_bytes()), "Phone privacy manifest differs")
    links = libraries(app / "DoseTap")
    require("libsqlite3" in links, "Missing SQLite linkage")
    verify_local_binary(app / "DoseTap", links)
    if signed:
        subprocess.run(["codesign", "--verify", "--strict", "--deep", app], check=True)
        entitlements = plistlib.loads(subprocess.check_output(
            ["codesign", "--display", "--entitlements", "-", "--xml", app]))
        local = plistlib.loads((ROOT / "ios" / settings["CODE_SIGN_ENTITLEMENTS"]).read_bytes())
        require(entitlements.get("com.apple.developer.team-identifier") == settings["DEVELOPMENT_TEAM"]
                and entitlements.get("application-identifier", "").endswith("." + BUNDLE_ID)
                and all(entitlements.get(k) == v for k, v in local.items())
                and not any("icloud" in k.lower() or "ubiquity" in k.lower() or "application-groups" in k
                            for k in entitlements), "Unexpected signed entitlements")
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
    require(not actual.get("INFOPLIST_KEY_DOSETAP_CERT_PINS") and not actual.get("DOSETAP_CERT_PINS"),
            "Unexpected pins in the local-only project")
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
    modes.add_parser("fixture", help="Verify and discard an unsigned local-only archive")
    modes.add_parser("inputs", help="Recheck the staged local-only build inputs").add_argument("digest")
    modes.add_parser("archive", help="Run tagged preflight and sign").add_argument("output", type=Path)
    args = parser.parse_args()
    signed = args.mode == "archive"
    require(not os.environ.get("XCODE_XCCONFIG_FILE"), "Remove the external Xcode settings override")
    require(not os.environ.get("DOSETAP_CERT_PINS") and not os.environ.get("DOSETAP_REVIEWED_PINS"),
            "Run the local-only builder without network credentials")
    if signed:
        require(args.output.suffix == ".xcarchive" and not os.path.lexists(args.output),
                "Choose a new .xcarchive path")
        revision = signing_revision()
        print("Signing source revision", revision, flush=True)
    with tempfile.TemporaryDirectory(prefix="dosetap-iphone-") as temp:
        run = Path(temp)
        project, settings = stage(run / "source")
        source_hash = fingerprint(run / "source")
        if args.mode == "inputs":
            require(source_hash == args.digest, "iPhone preflight source mismatch")
            return
        print("Staged input SHA-256", source_hash, flush=True)
        command = ["xcodebuild", "-project", project, "-scheme", "DoseTap", "-configuration", "Release",
                   "-destination", "generic/platform=iOS", "-derivedDataPath", run / "DerivedData"]
        check_settings(command, settings)
        if args.mode == "settings":
            return
        if signed:
            subprocess.run(["bash", "tools/release_preflight.sh", "v" + settings["MARKETING_VERSION"],
                            "--iphone-local", source_hash],
                           cwd=ROOT, check=True)
            signing_revision(revision)
            stage(run / "recheck")
            require(fingerprint(run / "recheck") == source_hash, "Inputs changed during tagged preflight")
        else:
            command += ["-jobs", "2", "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY="]
        archive = run / "DoseTap.xcarchive"
        result = subprocess.run(command + ["archive", "-quiet", "-archivePath", archive],
                                capture_output=True, text=True)
        if result.returncode:
            for line in (result.stdout + result.stderr).splitlines():
                if "error: " in line and "DOSETAP_CERT_PINS" not in line and "sha256/" not in line:
                    print(line, file=sys.stderr)
            raise ValueError("Xcode archive failed")
        digest = verify_archive(archive, settings, signed)
        print(f"iPhone family 1, no Watch, scheduled export or Files sharing, SQLite, privacy, local-only dependencies and export declaration verified. SHA-256 {digest}")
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
