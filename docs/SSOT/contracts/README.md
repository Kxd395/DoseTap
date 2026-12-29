# DoseTap SSOT contracts

Status: Current contract index
Last verified: 2026-12-24

| File | Status | Authority |
| --- | --- | --- |
| `DataDictionary.md` | Current | Field meaning and complete SQLite table inventory; DDL remains authoritative in the schema source |
| `api.openapi.yaml` | Current placeholder contract | Two non-medication endpoints only; no shipping runtime call site |
| `companion-targets.json` | Current | Machine-readable watch candidate guard and proposal-only widget/complication guard |
| [Watch companion contract](watch-companion.md) | Current (device candidate; acceptance open) | `DoseTapWatch` protocol, idempotency ledger, offline bathroom session policy, and nighttime safety boundaries |
| [Reviewed dose/sleep metrics](reviewed-dose-sleep-metrics.md) | Current bounded behavior | Four read-only durations and selected-night source inspection; broader acceptance remains open |
| [Reviewed awakening counts](reviewed-awakening-counts.md) | Defined for forthcoming implementation | Completed-episode, missingness, Dose 2 membership and consumer-adoption rules; no count delivery implied |

Archived contracts live under `docs/archive/contracts/` and do not apply to the current build.
