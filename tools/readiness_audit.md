# Version audit receipt

Each change to `MARKETING_VERSION` or `CURRENT_PROJECT_VERSION` needs an audit of a clean candidate and an independent review of the same Git tree. The [workflow](../WORKFLOW.md) also requires the tests for the changed areas. Keep the owner's dashboard, device records, findings and review files outside the shipping checkout.

## Review a candidate

Use the existing private dashboard workspace on the release Mac. Set `PRIVATE` to its root and `REVIEW` to the independent JSON review file in it. Start in the clean shipping checkout after committing the version change.

```bash
SOURCE="$(git rev-parse --show-toplevel)"
REVISION="$(git rev-parse HEAD)"
(
  cd "$PRIVATE" || exit 1
  python3 tools/readiness_audit.py audit --repo "$SOURCE" --watch-repo "$SOURCE"
)
```

Give a second reviewer the candidate revision and scope without the primary scores. Check the submitted commit and tree against `git rev-parse HEAD` and `git rev-parse 'HEAD^{tree}'`. Preserve earlier reviews in the private dashboard. Set `VERSION` and `BUILD` to the marketing version and build printed by `bash tools/check_app_version.sh`.

```bash
(
  set -e
  cd "$PRIVATE"
  python3 tools/readiness_audit.py ingest-review --repo "$SOURCE" \
    --version "$VERSION" --build "$BUILD" --reviewed-revision "$REVISION" --input "$REVIEW"
  bash tools/check_readiness_audit.sh --repo "$SOURCE" \
    --require-current-source --require-independent-audit
)
```

## Export the public receipt

The shipping tool reads the synchronized ledger and its rendered data. It checks that the active build has a primary audit and a distinct independent entry recorded in the review log. Run on macOS with full Git history.

```bash
python3 tools/readiness_audit.py audit --dashboard-dir "$PRIVATE/readiness-dashboard"
python3 tools/readiness_audit.py receipt --dashboard-dir "$PRIVATE/readiness-dashboard"
bash tools/check_readiness_audit.sh
git add -- readiness-dashboard/version.json
```

Commit the receipt separately and preserve the reviewed commit in the merge history. After a rebase or squash that removes it, regenerate evidence against the new source before merging.

## What CI checks

The app version job and release preflight check all six shipping configurations, the audited commit's version and tree, and its ancestry. A later documentation commit can keep the same receipt. Signing preflight also runs `bash tools/check_readiness_audit.sh --release` to detect a change to app code, the Xcode project, the package manifest or release tooling even when the version is unchanged. Renew the audit on the clean source before signing such a change. A version change cannot reuse the prior receipt. The digest identifies the private review for comparison by the owner. CI cannot authenticate the reviewer or see the findings from that digest. Check the exact shipping revision, any open device checks and distribution evidence in the private dashboard before making a release decision.
