#!/usr/bin/env python3
"""Verify DoseTap embeds DoseTapWatch.app and DoseTapStaging does not."""

import json
import sys


def main() -> int:
    data = json.load(sys.stdin)
    objs = data["objects"]
    root = objs[data["rootObject"]]

    targets = {objs[tid]["name"]: objs[tid] for tid in root["targets"]}
    for required in ("DoseTap", "DoseTapStaging", "DoseTapWatch"):
        if required not in targets:
            print(f"ERROR: missing target {required}", file=sys.stderr)
            return 1

    watch_target = targets["DoseTapWatch"]
    watch_prod_ref = watch_target.get("productReference")
    if not watch_prod_ref:
        print("ERROR: DoseTapWatch has no productReference", file=sys.stderr)
        return 1

    # DoseTap must embed DoseTapWatch.app under $(CONTENTS_FOLDER_PATH)/Watch (dstSubfolderSpec 16)
    dose_tap = targets["DoseTap"]
    found_embed = False
    for phase_id in dose_tap.get("buildPhases", []):
        phase = objs[phase_id]
        if phase.get("isa") != "PBXCopyFilesBuildPhase":
            continue
        if phase.get("name") != "Embed Watch Content":
            continue
        if str(phase.get("dstSubfolderSpec")) != "16":
            print(f"ERROR: Embed Watch Content dstSubfolderSpec={phase.get('dstSubfolderSpec')} (expected 16)", file=sys.stderr)
            return 1
        if phase.get("dstPath") != "$(CONTENTS_FOLDER_PATH)/Watch":
            print(f"ERROR: Embed Watch Content dstPath={phase.get('dstPath')}", file=sys.stderr)
            return 1
        file_refs = [objs[bf].get("fileRef") for bf in phase.get("files", [])]
        if watch_prod_ref not in file_refs:
            print("ERROR: Embed Watch Content does not contain DoseTapWatch.app", file=sys.stderr)
            return 1
        found_embed = True

    if not found_embed:
        print("ERROR: DoseTap is missing 'Embed Watch Content' phase for DoseTapWatch.app", file=sys.stderr)
        return 1

    # DoseTap must declare a target dependency on DoseTapWatch
    has_dep = any(
        objs[dep_id].get("target") in [tid for tid, t in objs.items() if t is watch_target]
        for dep_id in dose_tap.get("dependencies", [])
    )
    if not has_dep:
        print("ERROR: DoseTap is missing PBXTargetDependency on DoseTapWatch", file=sys.stderr)
        return 1

    # DoseTapStaging must NOT embed or depend on DoseTapWatch
    staging = targets["DoseTapStaging"]
    for phase_id in staging.get("buildPhases", []):
        phase = objs[phase_id]
        if phase.get("isa") == "PBXCopyFilesBuildPhase" and "Watch" in (phase.get("name") or ""):
            print("ERROR: DoseTapStaging must not have a Watch embed phase", file=sys.stderr)
            return 1
    for dep_id in staging.get("dependencies", []):
        dep_target_id = objs[dep_id].get("target")
        if dep_target_id and objs.get(dep_target_id, {}).get("name") == "DoseTapWatch":
            print("ERROR: DoseTapStaging must not depend on DoseTapWatch", file=sys.stderr)
            return 1

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
