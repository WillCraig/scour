# Mole parity — epic #70 coverage reconciliation

This document records how the Mole-parity epic (#70) closes the coverage gap
from the 2026-12-27 Mole 1.78.0 vs Scour 0.1.0 dry-run comparison, and how
the remaining differences are explained. The earlier scorecard harness was
retired during the Blood conversion (`bench/mo-parity/README.md`); this note
is the maintained reconciliation.

All runs below are **dry-run only**: `mo clean --dry-run` and
`scour clean --json …` with **no `--apply`**, no uninstaller flow, no
privileged commands, and no `sudo`. Nothing was deleted or moved by these
recorded runs.

## Fresh timed dry runs (2026-12-27)

| Command | Wall time | Items / footprint |
|---|---:|---|
| `mo clean --dry-run` (Mole 1.78.0) | 65.15 s | 572 items, 8.39 GB potential |
| `scour clean --json --include-global-caches` (default categories) | 4.25 s | 113 items listed, 24.88 GB; 9.05 GB reclaimable, 15.83 GB skipped |
| `scour clean --json --include-global-caches --category <all default + v1.1 + new categories>` | 10.23 s | 554 items listed, 74.40 GB; 10.96 GB reclaimable, 63.44 GB skipped |

The full parity invocation included the default categories, all v1.1
categories, and the new double opt-in categories
(`app-support-caches`, `dev-app-caches`, `dev-app-logs`, `apple-caches`,
`package-manager-purge`), plus `docker-desktop`/`colima` (report-only default
categories) and `simulator` (opt-in review footprint). `trash` and
`orphan-leftover` (issue #6, independent of this epic) were not part of the
timed comparison. The default invocation stays near the original ~4 s
result; the full parity pass remains far faster than Mole's ~65 s dry run.

The run exited `1` only because of non-fatal unreadable-path scan errors
(`errors[]`); no deletion occurred (`mode: "dry-run"`, `freed_bytes: 0`).

## Coverage reconciliation

### Shared overlap (unchanged)

The existing ancestor/descendant overlaps from the original comparison
remain: Homebrew cache, Chrome cache, cargo registry cache, and npm
`_cacache`. These were already covered before #70 and are not duplicated into
new categories.

### Mole-only buckets now covered by Scour

| Mole bucket (2026-12-27 comparison) | Scour category / mechanism | Gating and guards |
|---|---|---|
| User `~/Library/Caches` and `~/Library/Logs` sweeps | `library-caches`, `library-logs` (#4, already shipped) | double opt-in; running-app refusal; age thresholds; protected/symlink/mount/git guards |
| Application Support Electron caches/logs (Slack ~356.7 MB, other Electron apps) | `app-support-caches` (#64) | explicit app/cache-subdir allowlist; double opt-in; running owning app refusal; 14 d default threshold |
| Cursor caches + Cursor Agent worker logs | `dev-app-caches` + `dev-app-logs` (#65) | explicit enumerated paths; running Cursor refusal; 14 d cache / 30 d log thresholds |
| JetBrains IDE/Toolbox/Daemon logs | `dev-app-logs` (#65) | direct children of `~/Library/Logs/JetBrains`; JetBrains running refusal; 30 d threshold |
| Playwright MCP Chrome caches | `dev-app-caches` (#65) | only `mcp-chrome-*/Default/{Cache,Code Cache,GPU,Dawn*Cache}`; Chrome/Chromium running refusal |
| Zed npm cache + logs | `dev-app-caches` / `dev-app-logs` (#65) | `Zed/node/cache/*` and `~/Library/Logs/Zed`; Zed running refusal |
| OpenCode cache (`bin`, `models.json`) | `dev-app-caches` (#65) | exact two paths only; OpenCode running refusal |
| Help caches, Maps/GeoServices tiles, CrashReporter data | `apple-caches` (#66) | explicit paths; running owning-process refusal where applicable; `/Library/Logs/CrashReporter` is listed but refused `safe: false` (no sudo) |
| GoogleUpdater CRX cache + `.old` files, Chrome crash reports, old Chrome framework versions | `browser-cache` extension (#67) | explicit named paths only; running Chrome/GoogleUpdater refusal; old versions exclude `Current`, fail closed when current version/app writability is unknown; age threshold configurable (`browser_cache_days`) |
| Bundler cache, gem spec/package cache, npm logs | `package-manager-purge` (#68) | explicit enumerated paths; owning tool running refusal; normal deletion-time guards |
| Tool-native pnpm/Corepack/bun/pip/Go/gh/npm purges | `package-manager-purge` tool report (#68) | per-tool `would_reclaim: "unknown"` entries in `report_only_summary.package_manager_purge.tools`; purge commands are **never executed** in dry-run or apply; no sudo |
| Simulator data 22.14 GB / 13 devices (review-only) | `simulator` footprint summary (#69) | existing opt-in guarded device category plus report-only aggregate `report_only_summary.simulator` (`device_count`, `total_bytes`); absent from default scan |
| Docker Desktop data 6.52 GB | `docker-desktop` (#69) | report-only default category; always `safe: false`; never deleted even with `--apply`/explicit path; no sudo |
| Colima VM data 2.09 GB | `colima` (#69) | report-only default category; always `safe: false`; never deleted even with `--apply`/explicit path; no sudo |

Fresh full parity run coverage for the new/extended categories:

| Category | Items | Listed bytes | Safe bytes | Skipped bytes |
|---|---:|---:|---:|---:|
| `app-support-caches` | 7 | 397.62 MB | 397.62 MB | 0 |
| `dev-app-caches` | 17 | 540.06 MB | 0 | 540.06 MB |
| `dev-app-logs` | 24 | 352.25 MB | 7.47 MB | 344.78 MB |
| `apple-caches` | 174 | 128.91 MB | 0.30 MB | 128.61 MB |
| `browser-cache` (extended) | 44 | 932.29 MB | 820.56 MB | 111.73 MB |
| `package-manager-purge` | 15 | 32.65 MB | 0.22 MB | 32.44 MB |
| `docker-desktop` (report-only) | 1 | 6,515.20 MB | 0 | 6,515.20 MB (skipped/report-only) |
| `colima` (report-only) | 1 | 2,089.03 MB | 0 | 2,089.03 MB (skipped/report-only) |
| `simulator` review footprint | 13 devices | 22,262.24 MB | guarded per-device verdicts | report-only footprint summary |

### Why differing items are skipped, protected, or report-only

Every Mole cleanable item is represented in Scour output with an absolute
path and allocated byte size; when an item is not eligible it is listed
`safe: false` with an explicit reason rather than silently omitted. The fresh
full parity run's reason classes:

- **Protected by config** — user-protected paths from `~/.config/scour/config.toml`
  remain untouched; listed `safe: false`.
- **Too recent** — category age thresholds (defaults in `docs/SPEC.md`:
  14 d for app/cache categories, 30 d for dev-app logs, 14 d configurable
  `browser_cache_days` for browser extension items). Freshly written caches
  and logs are deliberately skipped until they age.
- **Running app/tool** — fail-closed process mapping refuses caches/logs of a
  running owning app/tool (Slack, Electron apps, Cursor, JetBrains, Zed,
  OpenCode, Chrome/Chromium for Playwright MCP/Chrome cleanup, CrashReporter,
  npm/Bundler/gem, etc.); re-checked at deletion time.
- **Report-only** — `docker-desktop` and `colima` are always `safe: false`
  and never selected or deleted under `--apply` or explicit path selection.
  Simulator's aggregate footprint summary is review-only; simulator *device*
  cleanup remains the pre-existing guarded opt-in behavior (Shutdown only,
  recency floor, runtime-use refusal, deletion via `simctl`).
- **Unknown current Chrome version / unwritable Chrome app / system
  CrashReporter location** — fail closed with a reason; no privilege
  escalation is attempted.
- **Symlinks, git-tracked paths, non-ignored untracked files, mount/device
  mismatches, unknown age** — inherited guards from `docs/SPEC.md` apply
  unchanged to every new category; protected/config-refused and symlinked
  candidates are listed skipped.

### Scour-only / deliberately out of scope

- **Uninstaller / app removal** (Mole's uninstaller flow) is explicitly out of
  scope; `orphan-leftover` (#6) is a separate opt-in, never an uninstaller.
- **System-owned or privileged locations** (for example
  `/Library/Logs/CrashReporter`) are listed for visibility but refused
  `safe: false`; Scour never invokes `sudo` and never prunes system caches or
  Docker/Colima/Simulator runtimes on its own.
- **Existing Scour-only items** remain: Xcode DerivedData (~6.46 GB),
  worktrees/scratch clones, Swift `.build`, cargo git checkouts, and opt-in
  `orphan-leftover`. They are intentionally in Scour's developer-focused
  scope and are not Mole parity gaps.
- **Library caches/logs** remain double opt-in (#4); they are discovered
  when explicitly named together with global scope, matching the existing
  contract. Dedicated categories (browser/apple/dev-app) take ownership of
  their explicit direct children when enabled in the same scan.
