# Mole vs scour head-to-head dry-run scorecard (redacted)

- Collected (UTC): 2026-12-17T22:56:09Z → 2026-12-17T23:15:26Z
- Host: macOS 27.0.1 / arm64
- mo: Mole version 1.76.0
- scour: scour 0.1.0 (engine source origin/main `b4d24ed`, verified SHA; built clean for this run; raw run used harness working tree at `eccd4fc`, later committed as `9b7cbd9` and rebased Dec 19 onto `c15b8b6` with review fixes — scorecard numbers below are the Dec 17 run before those fixes/engine #28)
- Load 1/5/15 min: before [3.35, 9.61, 22.94] → after [22.69, 70.17, 50.72]
- 1-min load during run (sampled max): 256.29
- Disk free on /: before 22.18 GB → after 20.86 GB
- Merged PRs at run time (#15–#24): #15, #16, #17, #18, #19, #20, #21, #22, #23, #24
- Environment: dry-run only; no `--apply`; no deletions; uninstaller excluded; stdin /dev/null; `NO_COLOR=1`, `MOLE_TEST_NO_AUTH=1`; sudo/osascript blocked.

> **Timing caveat:** Machine load was calm at start (1-min load 3.35) but external/background host activity spiked during the scour scan (sampled 1-min load peaked at 256.29; 5-min avg reached 77); free disk also changed during the window. Coverage comparison is the deliverable; durations are indicative only. Timings are NOT a performance benchmark.

## Commands used

- `mo clean --dry-run`
- `mo purge --dry-run`
- `mo installer --dry-run`
- `scour clean --json --include-global-caches --category <derived-data,xcresult,swift-build,rust-target,node-modules,next-build,git-worktree,scratch-clone,homebrew-cache,cargo-cache,npm-cache,pnpm-store,python-cache,ios-backup,time-machine-snapshot,browser-cache,installer,simulator,xctest-device,device-support,gradle-cache,maven-cache,bun-cache,library-caches,library-logs,orphan-leftover> --root <each existing mo purge root: 6 roots>`

## Command runs (redacted)

| Command | Start (UTC) | End (UTC) | Duration s | rc | Timeout | Load before 1/5/15 | Load during 1-min min–max | Load after 1/5/15 | Disk free before | Disk free after |
|---|---|---|---:|---:|---|---|---|---|---|---|
| `mo clean --dry-run` | 2026-12-17T22:56:11Z | 2026-12-17T22:57:40Z | 89.25 | 0 | False | 3.41/9.51/22.83 | 3.41–5.26 | 4.3/8.45/21.17 | 22.17 GB | 22.14 GB |
| `mo purge --dry-run` | 2026-12-17T22:57:40Z | 2026-12-17T22:58:15Z | 35.299 | 1 | False | 4.3/8.45/21.17 | 4.19–4.64 | 4.59/8.07/20.51 | 22.14 GB | 22.14 GB |
| `mo installer --dry-run` | 2026-12-17T22:58:15Z | 2026-12-17T22:58:16Z | 0.244 | 1 | False | 4.59/8.07/20.51 | 4.3–4.3 | 4.59/8.07/20.51 | 22.14 GB | 22.14 GB |
| `scour clean --json --include-global-caches --category <derived-data,xcresult,swift-build,rust-target,node-modules,next-build,git-worktree,scratch-clone,homebrew-cache,cargo-cache,npm-cache,pnpm-store,python-cache,ios-backup,time-machine-snapshot,browser-cache,installer,simulator,xctest-device,device-support,gradle-cache,maven-cache,bun-cache,library-caches,library-logs,orphan-leftover> --root <each existing mo purge root: 6 roots>` | 2026-12-17T22:58:16Z | 2026-12-17T23:15:25Z | 1029.324 | 1 | False | 4.59/8.07/20.51 | 3.67–256.29 | 22.69/70.17/50.72 | 22.14 GB | 20.86 GB |

## Run notes

- mo clean --dry-run rc=0: complete preview (1243 items, ~12.04 GB); output reported Trash skipped (Full Disk Access not granted to the terminal) and several categories skipped, so mo proposed 0 Trash items in this run.
- mo purge --dry-run rc=1: dry run incomplete (one artifact kept after inspection error), still listed 28 items (~1.18 GB) in the preview; nothing deleted.
- mo installer --dry-run rc=1: reported scan incomplete/unreadable scan locations after ~0.24s and listed 0 items; installer comparison is limited to scour's 2 installer findings (1 safe, 1 refused as younger than 30d).
- scour clean --json dry-run rc=1: valid schema_version 1 JSON, mode=dry-run, freed_bytes=0, selected=0, deleted=0; 353 non-fatal scan errors (352 unreadable during walk + 1 unreadable iOS backup directory) among 9705 listed items. These are permission/read errors, not deletions or apply failures.
- Scour invocation used all 26 merged non-Trash category ids explicitly (default v1 + v1.1 opt-ins + orphan-leftover), --include-global-caches, and the 6 existing mo purge roots from the user's mole purge_paths config; no --apply, --path, --selection-file, --older-than, --yes, or --permanent. Trash was excluded from scour (never default-on without explicit --category trash + --older-than N > 0).
- Uninstaller is excluded by design (no mo uninstall, no scour uninstaller) and is not counted as a gap.
- mo clean stdout also showed an informational 'Large files' section (Simulator data, Docker/Colima images, Gradle caches, AI-agent worktrees, etc.) and listed skipped areas; these informational lines were not part of mo's proposed clean-list rows and are not counted in mo totals.

## Attempt history

- Attempt 1 (2026-12-17T22:42:26Z–22:55:07Z): mo clean/purge/installer dry-runs ran (scour argv started 22:45:06Z), but scour dry-run hit the 600s harness timeout (rc=124, no JSON emitted) under load spikes; that attempt was discarded for comparison and one retry was authorized.
- Attempt 2 / retry (2026-12-17T22:56:09Z–23:15:26Z): full back-to-back sequence rerun with 1800s timeout. mo dry-runs completed first (clean rc=0; purge rc=1 partial; installer rc=1 incomplete) and scour dry-run started immediately after (22:58:16Z) and emitted valid JSON (rc=1 due non-fatal scan errors) at 23:15:25Z (1029s).

## Run state / PR state

- Queried: 2026-12-17T23:15:25Z (UTC)
- Merged in #15–#24: #15, #16, #17, #18, #19, #20, #21, #22, #23, #24
- Still open in #15–#24: none
- Credential helper calls blocked: 0

## Headline scorecard

| Metric | Items | Bytes |
|---|---:|---:|
| mo dry-run proposed (clean + purge + installer, non-contained rows) | 1271 | 13.22 GB |
| mo items with unknown size | 0 | — |
| — mo-clean | 1243 | 12.04 GB |
| — mo-purge | 28 | 1.18 GB |
| mo preview rows counted under an ancestor | 11 | — |
| scour total listed (non-contained) | 9703 | 101.56 GB |
| scour reclaimable (`safe: true`) | — | 5.18 GB |
| scour skipped (`safe: false`) | — | 96.38 GB |
| scour nested/contained rows | 2 | — |

| Overlap / gap | Items | Bytes |
|---|---:|---:|
| Matched paths (exact/ancestor/basename) | 1187 | 9.57 GB (mo) |
| — matched and scour-safe | 16 | 1.22 GB (mo) / 1.28 GB (scour) |
| — matched but scour-refused (unsafe) | 1171 | 8.35 GB (mo) / 26.80 GB (scour) |
| mo-only (not matched to any scour item) | 84 | 3.65 GB |
| — mo-only unknown size | 0 | — |
| scour-only listed, safe | 17 | 3.90 GB |
| scour-only listed, unsafe | 9575 | — |

- Share of mo proposed bytes matched by scour paths: 72.4% (safe overlap 9.2%)

## Category breakdown

| Category | mo items | mo bytes | scour items | scour safe bytes | matched | matched safe | matched refused | mo-only | mo-only bytes | scour-only safe | scour-only safe bytes |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| derived-data | 15 | 733.57 MB | 15 | 0 B | 15 | 0 | 15 | 0 | 0 B | 0 | 0 B |
| xcresult | 0 | 0 B | 8 | 5.10 MB | 0 | 0 | 0 | 0 | 0 B | 1 | 5.10 MB |
| swift-build | 0 | 0 B | 3 | 0 B | 0 | 0 | 0 | 0 | 0 B | 0 | 0 B |
| node-modules | 2 | 255.20 MB | 9 | 423.32 MB | 2 | 1 | 1 | 0 | 0 B | 4 | 191.05 MB |
| git-worktree | 0 | 0 B | 63 | 244.88 MB | 0 | 0 | 0 | 0 | 0 B | 1 | 244.88 MB |
| scratch-clone | 2 | 32.00 KB | 10 | 0 B | 2 | 0 | 2 | 0 | 0 B | 0 | 0 B |
| homebrew-cache | 4 | 117.24 MB | 1 | 171.52 MB | 4 | 4 | 0 | 0 | 0 B | 0 | 0 B |
| cargo-cache | 1 | 184.80 MB | 1 | 184.80 MB | 1 | 1 | 0 | 0 | 0 B | 0 | 0 B |
| npm-cache | 3 | 640.30 MB | 1 | 640.31 MB | 3 | 3 | 0 | 0 | 0 B | 0 | 0 B |
| pnpm-store | 0 | 0 B | 1 | 0 B | 0 | 0 | 0 | 0 | 0 B | 0 | 0 B |
| python-cache | 1 | 46.50 MB | 1 | 46.53 MB | 1 | 1 | 0 | 0 | 0 B | 0 | 0 B |
| simulator | 0 | 0 B | 7 | 0 B | 0 | 0 | 0 | 0 | 0 B | 0 | 0 B |
| device-support | 0 | 0 B | 1 | 0 B | 0 | 0 | 0 | 0 | 0 B | 0 | 0 B |
| gradle-cache | 0 | 0 B | 1 | 1.24 GB | 0 | 0 | 0 | 0 | 0 B | 1 | 1.24 GB |
| maven-cache | 0 | 0 B | 1 | 531.50 MB | 0 | 0 | 0 | 0 | 0 B | 1 | 531.50 MB |
| bun-cache | 0 | 0 B | 1 | 1.41 GB | 0 | 0 | 0 | 0 | 0 B | 1 | 1.41 GB |
| library-caches | 77 | 5.53 GB | 130 | 19.84 MB | 77 | 2 | 75 | 0 | 0 B | 4 | 19.78 MB |
| library-logs | 831 | 357.35 MB | 42 | 81.40 MB | 820 | 4 | 816 | 11 | 453.00 KB | 3 | 73.84 MB |
| installer | 0 | 0 B | 2 | 188.34 MB | 0 | 0 | 0 | 0 | 0 B | 1 | 188.34 MB |
| orphan-leftover | 262 | 1.71 GB | 9405 | 0 B | 262 | 0 | 262 | 0 | 0 B | 0 | 0 B |
| other/out-of-scope | 73 | 3.65 GB | 0 | 0 B | 0 | 0 | 0 | 73 | 3.65 GB | 0 | 0 B |

## Why mo-only items differ (grouped)

| Reason group | Items | Bytes | Unknown |
|---|---:|---:|---:|
| out-of-scope: Clang module cache in temp (mo general cleanup; no scour category) | 1 | 1.90 GB | 0 |
| mo-more-aggressive: mo-purge artifact type not covered by scour (Pods) | 1 | 829.00 MB | 0 |
| out-of-scope: old app bundle versions in /Applications (scour never modifies app bundles) | 1 | 784.80 MB | 0 |
| mo-more-aggressive: mo-purge artifact type not covered by scour (dist/) | 4 | 57.96 MB | 0 |
| out-of-scope: Ruby Bundler cache (mo general cleanup; no scour category) | 1 | 31.70 MB | 0 |
| mo-more-aggressive: mo-purge artifact type not covered by scour (Python venv) | 1 | 30.60 MB | 0 |
| out-of-scope: OpenCode cache (mo general cleanup; no scour category) | 2 | 9.70 MB | 0 |
| mo-more-aggressive: mo-purge artifact type not covered by scour (build/) | 4 | 2.61 MB | 0 |
| mo-more-aggressive: mo-purge artifact type not covered by scour (Python __pycache__) | 12 | 1.43 MB | 0 |
| scour-not-listed: library-logs inside scour scope (opt-in category merged; direct-child-only/guard difference) | 11 | 453.00 KB | 0 |
| out-of-scope: Python __pycache__ under project paths (mo general cleanup; no scour category) | 4 | 356.00 KB | 0 |
| mo-more-aggressive: mo-purge artifact type not covered by scour (.expo) | 1 | 303.00 KB | 0 |
| out-of-scope: mo general cleanup (no scour equivalent) | 32 | 242.00 KB | 0 |
| out-of-scope: Ruby gem cache (mo general cleanup; no scour category) | 7 | 204.00 KB | 0 |
| mo-more-aggressive: mo-purge artifact type not covered by scour (project .gradle) | 1 | 193.00 KB | 0 |
| mo-more-aggressive: mo-purge artifact type not covered by scour (.pytest_cache) | 1 | 37.00 KB | 0 |

## Why scour-only items differ (grouped)

| Reason group | Items | Bytes |
|---|---:|---:|
| scour-lists-unsafe: mo did not list/propose it (runtime <redacted-runtime> has a booted device; refusing devices on a runtime in use) | 6 | 17.30 GB |
| scour-lists-unsafe: mo did not list/propose it (pnpm store is prune-only: run `pnpm store prune` to reclaim unreferenced packages (reclaimable is prune-bounded/unknown); never wholesale-deleted) | 1 | 10.25 GB |
| scour-lists-unsafe: mo did not list/propose it (app inventory incomplete (app bundle <path> is a symlink; metadata not read); failing closed — cannot establish owning app absence) | 8210 | 10.15 GB |
| scour-lists-unsafe: mo did not list/propose it (protected by config rule <path>) | 60 | 8.38 GB |
| scour-lists-unsafe: mo did not list/propose it (newest DeviceSupport version is presumed current and is never deleted) | 1 | 7.02 GB |
| scour-lists-unsafe: mo did not list/propose it (does not match installer rule: file is 5d old, threshold is 30d — left untouched) | 1 | 6.43 GB |
| scour-lists-unsafe: mo did not list/propose it (simulator state is Booted only Shutdown devices are eligible) | 1 | 4.44 GB |
| scour-lists-unsafe: mo did not list/propose it (unpushed commits in <path>) | 10 | 3.31 GB |
| mo-scope-narrower: scour opt-in category bun-cache not reported by mo dry-runs | 1 | 1.41 GB |
| mo-scope-narrower: scour opt-in category gradle-cache not reported by mo dry-runs | 1 | 1.24 GB |
| scour-lists-unsafe: mo did not list/propose it (uncommitted or untracked changes in <path>) | 7 | 1.04 GB |
| mo-scope-narrower: scour opt-in category maven-cache not reported by mo dry-runs | 1 | 531.50 MB |
| scour-lists-unsafe: mo did not list/propose it (system/Apple-owned data is protected and never treated as an orphan candidate) | 1183 | 506.26 MB |
| scour-lists-unsafe: mo did not list/propose it (too recent: newest file is 0d old, threshold is 14d) | 14 | 370.42 MB |
| mo-scope-narrower: scour covers git-worktree, mo dry-runs did not report this path | 1 | 244.88 MB |
| scour-lists-unsafe: mo did not list/propose it (git status failed in <path>; failing closed) | 1 | 212.89 MB |
| mo-scope-narrower: scour covers node-modules, mo dry-runs did not report this path | 4 | 191.05 MB |
| mo-scope-narrower: scour covers installer, mo dry-runs did not report this path | 1 | 188.34 MB |
| scour-lists-unsafe: mo did not list/propose it (app appears to be running; its cache is refused) | 62 | 79.22 MB |
| mo-scope-narrower: scour opt-in category library-logs not reported by mo dry-runs | 3 | 73.84 MB |
| scour-lists-unsafe: mo did not list/propose it (too recent: newest file is 0d old, threshold is 30d) | 2 | 47.87 MB |
| scour-lists-unsafe: mo did not list/propose it (too recent: newest file is 3d old, threshold is 14d) | 6 | 23.37 MB |
| mo-scope-narrower: scour opt-in category library-caches not reported by mo dry-runs | 4 | 19.78 MB |
| scour-lists-unsafe: mo did not list/propose it (too recent: newest file is 9d old, threshold is 14d) | 4 | 6.14 MB |
| mo-scope-narrower: scour covers xcresult, mo dry-runs did not report this path | 1 | 5.10 MB |
| scour-lists-unsafe: mo did not list/propose it (stash entries exist in <path>) | 1 | 4.23 MB |
| scour-lists-unsafe: mo did not list/propose it (too recent: newest file is 7d old, threshold is 14d) | 1 | 2.65 MB |
| scour-lists-unsafe: mo did not list/propose it (too recent: newest file is 13d old, threshold is 14d) | 1 | 2.22 MB |
| scour-lists-unsafe: mo did not list/propose it (too recent: newest file is 12d old, threshold is 14d) | 1 | 552.96 KB |
| scour-lists-unsafe: mo did not list/propose it (too recent: newest file is 2d old, threshold is 14d) | 1 | 294.91 KB |
| scour-lists-unsafe: mo did not list/propose it (too recent: newest file is 4d old, threshold is 14d) | 1 | 147.46 KB |

## Matched items refused by scour (correct refusals)

| Category | Correct refusal reason | Items | mo bytes |
|---|---|---:|---:|
| library-caches | app appears to be running; its cache is refused | 38 | 4.90 GB |
| orphan-leftover | app inventory incomplete (app bundle <path> is a symlink; metadata not read); failing closed — cannot establish owning app absence | 262 | 1.71 GB |
| derived-data | too recent: newest file is 0d old, threshold is 1d | 15 | 733.57 MB |
| library-logs | too recent: newest file is 0d old, threshold is 30d | 807 | 348.92 MB |
| library-caches | too recent: newest file is 0d old, threshold is 14d | 13 | 331.54 MB |
| library-caches | too recent: newest file is 3d old, threshold is 14d | 1 | 261.70 MB |
| node-modules | uncommitted or untracked changes in <path> | 1 | 32.80 MB |
| library-caches | too recent: newest file is 4d old, threshold is 14d | 19 | 24.30 MB |
| library-caches | too recent: newest file is 5d old, threshold is 14d | 1 | 11.60 MB |
| library-logs | too recent: newest file is 6d old, threshold is 30d | 2 | 373.00 KB |
| library-logs | too recent: newest file is 3d old, threshold is 30d | 3 | 49.00 KB |
| scratch-clone | too recent: newest file is 9d old, threshold is 14d | 2 | 32.00 KB |
| library-logs | too recent: newest file is 15d old, threshold is 30d | 1 | 20.00 KB |
| library-logs | too recent: newest file is 2d old, threshold is 30d | 1 | 20.00 KB |
| library-logs | too recent: newest file is 8d old, threshold is 30d | 1 | 12.00 KB |
| library-caches | too recent: newest file is 1d old, threshold is 14d | 1 | 0 B |
| library-caches | too recent: newest file is 7d old, threshold is 14d | 1 | 0 B |
| library-caches | too recent: newest file is 9d old, threshold is 14d | 1 | 0 B |
| library-logs | too recent: newest file is 1d old, threshold is 30d | 1 | 0 B |

## Concrete gap / coverage difference list (ranked by bytes)

| Category | Classification | Items | Bytes | Largest item |
|---|---|---:|---:|---:|
| other/out-of-scope | mo-more-aggressive: mo-purge artifact type not covered by scour (Pods) | 1 | 829.00 MB | 829.00 MB |
| other/out-of-scope | mo-more-aggressive: mo-purge artifact type not covered by scour (dist/) | 4 | 57.96 MB | 38.80 MB |
| other/out-of-scope | mo-more-aggressive: mo-purge artifact type not covered by scour (Python venv) | 1 | 30.60 MB | 30.60 MB |
| other/out-of-scope | mo-more-aggressive: mo-purge artifact type not covered by scour (build/) | 4 | 2.61 MB | 1.00 MB |
| other/out-of-scope | mo-more-aggressive: mo-purge artifact type not covered by scour (Python __pycache__) | 12 | 1.43 MB | 524.00 KB |
| library-logs | scour-not-listed: library-logs inside scour scope (opt-in category merged; direct-child-only/guard difference) | 11 | 453.00 KB | 139.00 KB |
| other/out-of-scope | mo-more-aggressive: mo-purge artifact type not covered by scour (.expo) | 1 | 303.00 KB | 303.00 KB |
| other/out-of-scope | mo-more-aggressive: mo-purge artifact type not covered by scour (project .gradle) | 1 | 193.00 KB | 193.00 KB |
| other/out-of-scope | mo-more-aggressive: mo-purge artifact type not covered by scour (.pytest_cache) | 1 | 37.00 KB | 37.00 KB |

- `scour-not-listed` / `candidate-gap` / `missing-category` rows are follow-up gap candidates in supported categories; `mo-more-aggressive` rows are broader mo scope/age/guard differences, not necessarily scour bugs.

## Top mo-only items (redacted)

| Category | Kind (redacted) | Size (mo) | Origin | Classification |
|---|---|---:|---|---|
| other/out-of-scope | mo clean: Clang module cache (temp) | 1.90 GB | mo-clean | out-of-scope: Clang module cache in temp (mo general cleanup; no scour category) |
| other/out-of-scope | mo purge: Pods | 829.00 MB | mo-purge | mo-more-aggressive: mo-purge artifact type not covered by scour (Pods) |
| other/out-of-scope | mo clean: old app bundle version (out-of-scope) | 784.80 MB | mo-clean | out-of-scope: old app bundle versions in /Applications (scour never modifies app bundles) |
| other/out-of-scope | mo purge: dist/ | 38.80 MB | mo-purge | mo-more-aggressive: mo-purge artifact type not covered by scour (dist/) |
| other/out-of-scope | mo clean: Ruby Bundler cache | 31.70 MB | mo-clean | out-of-scope: Ruby Bundler cache (mo general cleanup; no scour category) |
| other/out-of-scope | mo purge: Python venv | 30.60 MB | mo-purge | mo-more-aggressive: mo-purge artifact type not covered by scour (Python venv) |
| other/out-of-scope | mo purge: dist/ | 16.30 MB | mo-purge | mo-more-aggressive: mo-purge artifact type not covered by scour (dist/) |
| other/out-of-scope | mo clean: OpenCode cache | 7.00 MB | mo-clean | out-of-scope: OpenCode cache (mo general cleanup; no scour category) |
| other/out-of-scope | mo clean: OpenCode cache | 2.70 MB | mo-clean | out-of-scope: OpenCode cache (mo general cleanup; no scour category) |
| other/out-of-scope | mo purge: dist/ | 2.00 MB | mo-purge | mo-more-aggressive: mo-purge artifact type not covered by scour (dist/) |
| other/out-of-scope | mo purge: build/ | 1.00 MB | mo-purge | mo-more-aggressive: mo-purge artifact type not covered by scour (build/) |
| other/out-of-scope | mo purge: build/ | 987.00 KB | mo-purge | mo-more-aggressive: mo-purge artifact type not covered by scour (build/) |

## Top scour-only items (redacted)

| Category | Safe | Size (scour) | Reason |
|---|---|---:|---|
| pnpm-store | False | 10.25 GB | pnpm store is prune-only: run `pnpm store prune` to reclaim unreferenced packages (reclaimable is prune-bounded/unknown); never wholesale-deleted |
| simulator | False | 10.04 GB | runtime <redacted-runtime> has a booted device; refusing devices on a runtime in use |
| device-support | False | 7.02 GB | newest DeviceSupport version is presumed current and is never deleted |
| orphan-leftover | False | 6.52 GB | app inventory incomplete (app bundle <path> is a symlink; metadata not read); failing closed — cannot establish owning app absence |
| installer | False | 6.43 GB | does not match installer rule: file is 5d old, threshold is 30d — left untouched |
| simulator | False | 5.11 GB | runtime <redacted-runtime> has a booted device; refusing devices on a runtime in use |
| simulator | False | 4.44 GB | simulator state is Booted only Shutdown devices are eligible |
| orphan-leftover | False | 2.13 GB | app inventory incomplete (app bundle <path> is a symlink; metadata not read); failing closed — cannot establish owning app absence |
| bun-cache | True | 1.41 GB | Bun install cache (<path>) |
| simulator | False | 1.31 GB | runtime <redacted-runtime> has a booted device; refusing devices on a runtime in use |
| git-worktree | False | 1.24 GB | unpushed commits in <path> |
| gradle-cache | True | 1.24 GB | Gradle cache (<path>); regenerated on demand |

## Follow-up disposition (2026-12-19)

- **Genuine gap fixed:** `library-logs` missed 11 top-level regular log files (453 KB) directly under `~/Library/Logs` because enumeration accepted only directories/symlinks. Fixed in PR #28 (merged `c15b8b6`): direct-child regular files are now enumerated for `library-logs` only, with the same fail-closed guards (global scope, 30-day `library_logs_days` age gate, protected paths, symlink refusal, deletion-time re-check). Fixture/contract tests cover old-safe, fresh/protected/symlink refused, and apply. The scorecard above remains the historical Dec 17 run (before #28); a fresh run would list those files.
- **Out of scope (documented, not implemented):**
  - Clang module cache in temp (1.90 GB): lives under temp paths outside scour's explicitly enumerated global locations; scour intentionally does not search temp directories or add broad cleanup categories, and lowering guard/enumeration rules just to match mo was out of bounds.
  - `Pods` (829.00 MB): dependency directory managed by CocoaPods, not a build artifact; deleting it breaks offline builds and is not an enumerated marker-based category. No project-local artifact category added.
  - old `/Applications` app bundle version (784.80 MB): scour never modifies installed app bundles; the uninstaller is excluded by design.
  - Other mo-only purge/general cleanup types (Ruby Bundler/gem caches, OpenCode cache, Python venv/`__pycache__`, `dist/`, `build/`, `.expo`, project `.gradle`, `.pytest_cache`): broader mo scope, not scour developer-artifact categories; left out rather than chasing parity by weakening safety or expanding deletion surface.
- **Harness review fixes:** preflight calls now use the sandboxed env; `assert_safe_argv` is a fail-closed allowlist by executable/subcommand/flag; mo preview-list backup is persisted on disk and SIGINT/SIGTERM/SIGHUP restore via finally (SIGKILL residual risk documented); redacted report scrubs command display strings; `local-details.md` is opt-in (`--local-details`); unknown `--categories` are rejected.

## Behavior differences (not gaps)

- mo clean defaults to moving files to Trash; scour never defaults to Trash (deletion only via `clean --apply` or explicit selection).
- mo `clean` also covers general macOS/app caches, logs, system caches (needs sudo), browser caches and orphan app leftovers; scour is an opinionated developer-artifact cleaner plus opt-in dev caches with fail-closed guards.
- mo `uninstall` was not run (excluded by design).
- scour reports allocated bytes (`safe` / `reason` per item); mo preview sizes are human-rounded base-10 all-items figures, so byte comparisons are approximate.
- mo dry-run with `MOLE_TEST_NO_AUTH=1` does not preview sudo-only system caches.

## Caveats

- Dry-run scans are IO-heavy; machine load was recorded before/during/after when available. Do not read durations as a performance benchmark when load was busy.
- Raw outputs and the opt-in local details file (`--local-details`) contain personal paths and are kept untracked under the raw output directory, never committed.
- Only repository-appropriate aggregate summaries appear in this redacted report.
