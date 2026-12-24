#!/usr/bin/env bash

set -euo pipefail

if ! command -v rg >/dev/null 2>&1; then
  echo "FAIL: ripgrep (rg) is required; install it before running repository checks." >&2
  exit 1
fi

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

manifest="docs/SSOT/contracts/companion-targets.json"
project="ios/DoseTap.xcodeproj"
pbx="$project/project.pbxproj"

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

jq -e '.schema_version == 2' "$manifest" >/dev/null || fail "unsupported companion manifest schema"
status="$(jq -r '.support_status' "$manifest")"

case "$status" in
  proposal_only)
    [[ "$(jq '.supported_targets | length' "$manifest")" == "0" ]] || fail "proposal_only requires zero supported targets"
    [[ ! -e watchos/DoseTapWatch ]] || fail "watch source present while proposal_only"
    ;;
  watch_candidate_acceptance_open|watch_supported)
    [[ "$(jq -c '[.supported_targets[].name]' "$manifest")" == '["DoseTapWatch"]' ]] || fail "only DoseTapWatch may be promoted"
    jq -e '.supported_targets[0]
      | .bundle_id == "com.dosetap.ios.watchkitapp"
      and .companion_bundle_id == "com.dosetap.ios"
      and .app_group == null
      and (.entitlements | length) == 0
      and .complications == "deferred"
      and (.acceptance | length) > 0' "$manifest" >/dev/null || fail "DoseTapWatch manifest identity/scope invalid"
    [[ -f watchos/DoseTapWatch/DoseTapWatchApp.swift ]] || fail "watch app entry point missing"
    [[ -f .github/workflows/ci-watch.yml ]] \
      && grep -q -- '-scheme DoseTapWatch' .github/workflows/ci-watch.yml \
      && grep -q 'generic/platform=watchOS Simulator' .github/workflows/ci-watch.yml \
      && grep -q 'check_watch_embedding.sh' .github/workflows/ci-watch.yml \
      || fail "watch CI build/embedding job missing"
    [[ -f "$project/xcshareddata/xcschemes/DoseTapWatch.xcscheme" ]] || fail "shared DoseTapWatch scheme missing"
    ;;
  *)
    fail "unknown companion support status: $status"
    ;;
esac

# Widgets and watch complications remain proposal-only
[[ ! -e ios/DoseTap/Widget ]] || fail "widget source returned to shipping tree"

watch_proposal="$(jq -r '.proposal_sources.watchos' "$manifest")"
widget_proposal="$(jq -r '.proposal_sources.widget' "$manifest")"
[[ -f "$watch_proposal/DoseTapWatchApp.swift" ]] || fail "watchOS proposal reference is missing"
[[ -f "$widget_proposal/DoseTapWidgets.swift" ]] || fail "widget proposal source is missing"
[[ -f "$widget_proposal/SharedDoseState.swift" ]] || fail "widget shared-state proposal is missing"

if grep -Eq 'DoseTapWidgets|SharedDoseState|WatchComplications|WatchDoseViewModel' "$pbx"; then
  fail "proposal-only companion source is referenced by the shipping Xcode project"
fi

if grep -Eq 'product-type\.(app-extension|watchkit2-extension|widgetkit-extension|watchkit-extension)' "$pbx"; then
  fail "extension targets are not promoted"
fi

if rg -n 'WatchDoseViewModel|SharedDoseState|\bimport WidgetKit\b|@main.*Widget' watchos ios/DoseTap --glob '*.swift'; then
  fail "proposal or widget code exists in shipping source"
fi

# Target and scheme inventory
project_listing="$(xcodebuild -project "$project" -list -json 2>/dev/null)"
extra_targets="$(jq -r '.project.targets[]?, .project.schemes[]?' <<<"$project_listing" | grep -Ei 'watch|widget|complication' | sort -u | grep -vx 'DoseTapWatch' || true)"
if [[ -n "$extra_targets" ]]; then
  printf '%s\n' "$extra_targets" >&2
  fail "an undeclared companion target or scheme exists"
fi

# Verify Xcode embedding graph (DoseTap embeds DoseTapWatch; DoseTapStaging does not)
if [[ "$status" != "proposal_only" ]]; then
  graph="$(plutil -convert json -o - "$pbx")"
  python3 tools/companion_embed_check.py <<<"$graph" || fail "embed graph invalid"
fi

# WatchConnectivity on iPhone confined strictly to ios/DoseTap/Watch/
wc_outside="$(rg -n '\b(import WatchConnectivity|WCSession)\b' ios/DoseTap --glob '*.swift' | grep -v '^ios/DoseTap/Watch/' || true)"
if [[ -n "$wc_outside" ]]; then
  printf '%s\n' "$wc_outside" >&2
  fail "WatchConnectivity usage must remain confined to ios/DoseTap/Watch/"
fi

# Watch app must never touch iPhone persistence or dose mutation APIs
if rg --pcre2 -n 'SessionRepository|EventStorage|setDose[12]Time|saveDose|clearDose[12]|incrementSnooze|\bskipDose2\((?!userConfirmed:)' watchos --glob '*.swift'; then
  fail "watchOS source references iPhone persistence or dose mutation vocabulary"
fi

# transferUserInfo on watchOS confined strictly to WatchCommandSender.swift
transfer_outside="$(rg -ln 'transferUserInfo' watchos --glob '*.swift' | grep -vx 'watchos/DoseTapWatch/Connectivity/WatchCommandSender.swift' || true)"
if [[ -n "$transfer_outside" ]]; then
  printf '%s\n' "$transfer_outside" >&2
  fail "transferUserInfo must be confined to watchos/DoseTapWatch/Connectivity/WatchCommandSender.swift"
fi

printf 'Companion target contract passed: DoseTapWatch candidate (%s); widgets and complications remain proposal-only.\n' "$status"
