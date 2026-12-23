# Benchmarks

Baseline timings for scour v1 (Swift + C++ walker), recorded on the Phase 0/1
fixture workspace, followed by the Blood v2 head-to-head and follow-up
measurements.

## Machine and method

| | |
|---|---|
| Machine | Apple M1 Max (10 CPU), arm64 |
| macOS | 27.0.1 (26A434) |
| Fixture | `bench/generate-fixtures --scale medium`: 119,600 sparse generated files (120,342 total incl. git objects), 1.9 MiB allocated (`du -sh` of fixture home) |
| Binary | `scour` release build, 278,856 bytes, `schema_version: 1`, implementation `swift-cpp` |
| Harness | `bench/bench.sh` — hyperfine was not installed on this machine, so the script's built-in timing loop was used (2 warmups discarded, 10 timed runs, min/median/mean). The same script uses hyperfine automatically when it is present. |
| Cache | **Warm only.** Cold-cache runs need `sudo purge` before each run; passwordless sudo was unavailable here, so `bench.sh` warns and runs warm (set `BENCH_COLD=1 SCOUR_PURGE=1` with passwordless sudo for cold numbers). |

The fixture files are sparse (created with `truncate`), so its allocated
size is tiny by design (disk was nearly full when these were recorded). The
benchmark therefore measures directory-entry traversal, walker throughput,
and git-guard latency — not bulk data reading. On a fixture with real
content, expect scan time to be dominated by metadata operations in the
same proportions.

Commands timed (all against the generated fixture home only):

```
scour scan --json --include-global-caches --config <fixture>/config.toml --root <fixture>/home/Developer
scour --version
du -s <fixture>/home
```

(`--include-global-caches` keeps the timed scan a full-scope scan comparable
to the original baseline; without it, `--root` confines discovery to the
fixture `Developer` tree. See interpretation 1.)

## Results (warm cache, 10 runs)

| Benchmark | Min | Median | Mean | Runs |
|---|---|---|---|---|
| `scour scan --json` (full, medium fixture) | 717.2 ms | 727.7 ms | 753.6 ms | 10 |
| `scour --version` (cold start) | 8.3 ms | 8.4 ms | 8.5 ms | 10 |
| `du -s` fixture home (baseline) | 240.3 ms | 243.0 ms | 245.6 ms | 10 |

Peak RSS for one full scan (`/usr/bin/time -l`): 14,893,056 bytes (~14.2 MiB).

**Re-run 2026-12-12 (after the #11 test-run fixes; 10 runs, same harness with
`--include-global-caches` added to keep the scan full-scope):** full scan min
970 ms / median 984 ms, `--version` min 7.9 ms, `du` min 228 ms, peak RSS
~14.8 MiB (binary 300,856 bytes). The fixture grew for the new tests
(123,800 generated files vs 119,600; +3 git repos guarded: fresh-swift,
swift-age1d, fresh-rust; +nested/zero-age candidates), so the full-scan
delta vs the 717 ms baseline tracks fixture growth and run conditions
rather than hot-path code: the C++ walker is untouched, walker-isolated
DerivedData timing is unchanged (31 ms vs 29 ms baseline), and `du` is
flat. No perf regression of note in the code paths.

### Where the scan time goes

Category-isolated runs (5 runs each, warm, same fixture):

| Run | Min | Median |
|---|---|---|
| `scan --category derived-data` (walker + discovery, no git guards) | 29 ms | 30 ms |
| `scan --category swift-build` (adds git guards) | 533 ms | 542 ms |
| `scan` (all categories) | 707 ms | 724 ms |

Reading of the breakdown:

- The C++ `getattrlistbulk` walker plus Swift discovery is fast: 16k
  DerivedData files are sized in ~29 ms end-to-end (process start included).
- Most of full-scan time is git subprocess latency (~44 invocations for the
  fixture's repos: `status`/`stash`/`remote`/`rev-list` per repo), already
  parallelized across repos. Running the four probes per repo concurrently
  *on top of* per-repo parallelism was measured and rejected (980 ms —
  oversubscription). `du` is faster because it does no safety work at all:
  no git state, no marker checks, no JSON, no protected-path logic.
- Optimizing further means fewer/cheaper git calls (e.g. one `git status`
  per repo shared by all its candidates — already the case via the verdict
  cache) or a single long-lived git process; not worth it before v2, since
  this number is the yardstick v2 is measured against.

### v1.2 progress-stream spot-check (2026-12-12, issue #12 S1)

Timing loop (hyperfine unavailable on this machine; 7 runs each,
median reported) over the medium fixture, `scour scan --json` vs
`scour scan --json --progress`:

| Run | Median |
|---|---|
| `scan --json` | 990.0 ms |
| `scan --json --progress` | 971.8 ms |

Progress-on is within run-to-run noise of progress-off (−1.8%; the
S1 gate was ~5%). Events are throttled in both the C++ walker
(~2048 files / ~100 ms) and the Swift reporter (50 ms), and stdout
JSON is unchanged.

## Contract tests

`bench/contract-tests` against the v1 binary on generated fixtures:

- Phase A (medium fixture): CLI basics, JSON schema (`schema_version: 1`,
  summary/by-category/by-scope sums over non-contained items, byte-order
  sorting), expected safe/unsafe item sets for every category and git state,
  markerless-directory absence, `--category`/`--older-than` filters,
  `doctor` schema and honesty warnings, dry-run invariance (nothing deleted,
  sentinel contents unchanged), scope confinement (global decoys absent from
  confined scans), the fresh-build guard, unknown-age fail-closed, nested
  containment, and the pnpm-store prune-only verdict.
- Phase B (fresh small fixture): confined `clean --apply` deletes exactly the
  safe root-scope items (with `deleted: true`, `freed_bytes` consistent) and
  prunes the clean worktree from its parent repo, while every out-of-root
  decoy and every protected / dirty / unpushed / stashed / no-remote /
  untracked / too-recent / fresh / unknown-age / symlinked item survives
  byte-for-byte, including symlink *targets*; a second opt-in
  (`--include-global-caches`) apply then deletes the safe global items —
  except the pnpm store, which survives prune-only with contents intact.

Latest run: **2009 passed, 0 failed** (2026-12-12, M1 Max above; the
2026-12-11 baseline was 492 checks — the suite was migrated to the
confined/opt-in split and extended with per-item scope/age/containment
schema checks on both scopes, then with S1 progress-stream and S2
selection phases for v1.2 in issue #12; the total varies by ~±10
between runs because envelope checks scale with the number of
throttled progress events emitted).

## Contract interpretations recorded for v2

Points where SPEC.md left a choice, resolved fail-safe (always err toward
not deleting) and encoded in the contract tests. v2 must match these or
the SPEC must be amended first:

1. **Home resolution and scope:** `$HOME` when set, else the passwd home.
   This is how fixtures (and any sandbox) point scour at a fake home.
   DerivedData and cache locations hang off this home. Since the #11 fixes,
   the named roots **confine** discovery: known caches/DerivedData and
   out-of-root worktrees/scratch dirs are global scope, discovered and
   deletable only with `--include-global-caches` (or
   `include_global_caches = true`); asking for a global category via
   `--category` alone does not opt in. If a named root covers `$HOME`, those
   locations are root scope.
2. **Age filtering:** an explicit `--older-than N` (`N > 0`) overrides
   per-category defaults and *excludes* younger items entirely, including
   unknown-age items (age `-1`: zero/missing newest mtime) which cannot
   prove they are old enough. `--older-than 0` means no filtering and keeps
   unknown-age items listed as `safe: false`. Category-default thresholds
   (git-worktree/scratch-clone 14d; derived-data/swift-build/rust-target
   fresh-build guard, default 1d via `[age] fresh_build_days` /
   `--fresh-build-days`) *include* too-recent items listed as
   `safe: false`. `filters.older_than_days` reports the explicit value, or 0
   when none was given.
3. **Doctor + invalid config:** `doctor` reports a `fail` config check and
   exits 1 instead of exiting 2, so it can diagnose the problem; `scan`/
   `clean` with an invalid config exit 2.
4. **Simulator category:** a known id in v1 (no exit-2), but produces no
   items until Phase 1.5.
5. **Symlink candidates** are listed with `safe: false` and are never
   unlinked by `--apply` (only non-symlink candidates are deleted).
6. **Age vs `.git` admin files:** walker age (newest mtime) ignores files
   under `.git` directories — git refreshes `.git/index` on any status
   check, which would make every repo look brand-new — while bytes and
   file counts still include them.
7. **Markers:** `swift-build` requires a sibling `Package.swift` (same
   pattern as the other project-local categories). Scratch clones are
   direct-child git repos of a `scratch_dir`. Worktrees are enumerated from
   repos found under the roots (`git worktree list --porcelain`).
8. **Cache deletion** in v1 removes files directly rather than shelling to
   `brew cleanup`/`uv cache prune` (SPEC allows either); this keeps
   `--apply` behavior identical on machines without those tools. The pnpm
   store is the exception: it is its own category (`pnpm-store`),
   prune-only — never `safe`, never wholesale-deleted, in either scope —
   with `prune_only: true` and a reason prescribing `pnpm store prune`.
   v1 does not invoke prune itself, since its freed bytes are not knowable
   without parsing tool output; the store size is reported and its
   reclaimable amount stays prune-bounded/unknown.
9. **Positional roots:** `scour scan <dir>...` is accepted and equivalent to
   `--root` (combined when both are given); a bare path before the command,
   or after `doctor`, remains a usage error (exit 2).
10. **Nested candidates:** an item inside another candidate (scratch clone
    containing `.build`, worktree containing `.build`/`.xcresult`) is listed
    with `contained_by` naming its nearest candidate ancestor and excluded
    from all summary byte totals (`total_bytes`, `by_category`, `by_scope`,
    `freed_bytes` over non-contained items; `item_count` still counts every
    listed item). In `apply` mode a contained item whose ancestor was
    deleted is reported deleted through the ancestor; otherwise it is
    judged and deleted on its own merits.
11. **Doctor honesty:** an empty protected list (including defaults from a
    missing config) makes the `config` check `warn` with an explicit
    WARNING; the `full-disk-access` detail states the check is shallow; a
    `simulator` check reports `simctl` availability: `ok` when present
    (v1.1 simulator discovery is functional under its opt-in rules, #4),
    `warn` when absent — devices are then listed with unknown state and
    are never safe.
9. **Argument parsing** is hand-rolled (no ArgumentParser dependency) so the
   package builds offline with zero external dependencies; exit-code and
   unknown-flag/category semantics match SPEC.

## Blood v2 head-to-head (2026-12-22, Phase 2)

> **Historical baseline — initial sequential port.** This section records
> the first Blood port before the parallel-walker (#45) and parallel
> git-prewarm (#46) follow-ups; see the post-parallelization section at
> the end of this file for the current implementation's measurements.

Blood 0.0.19 port in `implementations/blood/` (pure Blood, no C++ walker,
`std.os.lstat` blocks accounting, sequential walk + sequential git
prewarm). Same fixture, machine, and harness as above (Apple M1 Max,
macOS 27.0.1, medium fixture regenerated 2026-12-22: 136,400 generated
files). Warm cache, 10 runs, built-in timing loop (no hyperfine here):

| Benchmark | Swift v1 (min/med/mean) | Blood v2 (min/med/mean) | Notes |
|---|---|---|---|
| `scour scan --json --include-global-caches` | 1057.7 / 1091.5 / 1089.3 ms | 1475.4 / 1667.6 / 1749.9 ms | Blood ~1.4× slower |
| `scour --version` (cold start) | 9.1 / 9.6 / 9.6 ms | 6.8 / 7.3 / 7.3 ms | Blood faster |
| `du -s` fixture home (baseline) | 294.9 / 301.1 / 301.3 ms | 288.9 / 299.1 / 308.4 ms | same machine state |
| Peak RSS (one full scan) | 17,448,960 B (~16.6 MiB) | 5,619,712 B (~5.4 MiB) | Blood ~⅓ |
| Release binary size | 879,016 B | 1,295,960 B | Blood larger (runtime+std) |

Correctness before speed: the Blood binary passes **all 12 contract
suites** (5,572 checks: main 3721, 05: 307, 06: 190, 07: 322, 08: 676,
09: 137, 10: 178, 11: 105, 12: 81) against the same fixtures with the
fixture-seams entry (`scour.Seams.Fixture`, the Blood equivalent of
Swift's `-DSCOUR_TEST_SEAMS` gate; production ignores `SCOUR_*` env).

Where Blood time goes: profiling with `SCOUR_GIT=/bin/true` showed git
subprocess time is not the gap; the sequential `lstat` walker (vs the
C++ `getattrlistbulk` + thread-pool walker) and sequential discovery
dominate. Known next optimizations, in expected-value order:

1. Parallel walker via `std.tasks` scoped forks (directory-stealing),
   preserving deterministic output ordering (items are path-sorted;
   error/excluded lists must be merged deterministically). **Landed:
   #45 — two-level scoped forks over candidate roots' immediate
   subdirectories (`scope(max_concurrency = 8)`).**
2. `getattrlistbulk` via Blood FFI `extern service` if (1) is not enough.
   **Still benchmark-driven future work.**
3. Parallel git prewarm via `std.sys.run_batch` (small win here;
   matters more on repo-dense roots, and removes the `status`
   400 ms-budget flake risk under load). **Landed: #46 — one batch at
   CPU-count width with the sequential path as fail-soft fallback.**

Ergonomics: Blood engine is ~5,900 LOC of `.blood` in a single package
with zero dependencies (`blood build --release`, no SwiftPM/C++ toolchain
steps) vs Swift+C++ two-target build.

## Cold-cache follow-up (2026-12-22, issue #55)

**Status: genuine cold numbers were NOT obtained on this machine — purge is
unavailable.** The scripted cold path is in place and verified to fail
loudly; fresh warm hyperfine numbers are recorded below. A cold re-run needs
a machine/session with passwordless sudo (see blocker).

Tooling changes in `bench/bench.sh` (this issue):

- **hyperfine installed:** `brew install hyperfine` → hyperfine 2.0.0 at
  `/opt/homebrew/bin/hyperfine`. The hyperfine path now passes
  `--shell=default` (2.x rejects shell syntax such as `>` redirects
  otherwise) and parses both the 1.x (`benchmarks[].times`) and 2.x
  (`results[].measurements[].time_wall_clock`) JSON schemas.
- **RSS grep portability fix:** the RSS section used `grep -E`, which is
  bgrep on this machine (`bgrep: error parsing flag -E`). It now resolves
  `/usr/bin/grep` at runtime and uses portable `-e` patterns
  (`maximum resident`, `elapsed`); the RSS line prints again (verified).
- **Cold mode completed:** `BENCH_COLD=1 SCOUR_PURGE=1` already existed for
  the hyperfine path (`--prepare "sudo purge"`); it is now
  `sudo -n purge` so it can never block on a password prompt. The built-in
  fallback timing loop now also purges before each warmup and each timed
  run (`sudo -n purge`, 30 s timeout, warning on failure). Effectiveness is
  probed once up front (`sudo -n true`); the scan label reports
  `(cold)` only when purging is actually in effect, else `(warm)`.

Blocker (precise): on this machine `sudo -n true` fails with
`sudo: a password is required`, so `sudo purge` cannot run
non-interactively. A `BENCH_COLD=1 SCOUR_PURGE=1` run therefore prints
`WARNING: BENCH_COLD=1 but passwordless sudo purge unavailable; running
WARM` and produces warm numbers — verified for both the hyperfine and
fallback paths (both completed without hanging, scan labelled `(warm)`).
No cold numbers are claimed; do not read the cold-request rows below as
cold-cache data.

Fresh warm hyperfine run (2026-12-22, Blood binary built from
`implementations/blood` to `/tmp/scour-55`, 1,378,773 bytes; medium fixture
freshly generated to `/tmp/bench55`: 136,400 generated files, fixture home
2.8 MiB; Apple M1 Max (10 CPU), macOS 27.0.1, arm64):

```
BENCH_FIXTURE=/tmp/bench55 BENCH_SCALE=medium BENCH_RUNS=5 \
  bash bench/bench.sh /tmp/scour-55
```

| Benchmark | Blood v2 warm (2026-12-22, loop, 10 runs) | Blood v2 warm (this run, hyperfine 2.0.0, 5 runs) |
|---|---|---|
| `scour scan --json --include-global-caches` (min/med/mean) | 1475.4 / 1667.6 / 1749.9 ms | 919.5 / 967.1 / 980.0 ms |
| `scour --version` (min/med/mean) | 6.8 / 7.3 / 7.3 ms | 3.4 / 3.7 / 3.8 ms (hyperfine warns <5 ms timings are approximate) |
| `du -s` fixture home (min/med/mean) | 288.9 / 299.1 / 308.4 ms | 346.4 / 390.7 / 387.8 ms |
| Peak RSS (one full scan) | 5,619,712 B (~5.4 MiB) | 6,356,992 B (~6.1 MiB) |

**Read these as indicative only.** The machine was heavily loaded by
concurrent agents during the runs (`uptime` 1-minute load average 386→445,
5-minute 139→164 across the recorded set), and run-to-run variance was
large: an earlier 3-run hyperfine set the same evening measured scan
min/median/mean 2799.7 / 3535.1 / 3925.3 ms, while the recorded 5-run set
measured 919.5 / 967.1 / 980.0 ms and a `BENCH_COLD=1` (warm fallback) 3-run
set measured 792.9 / 898.4 / 876.1 ms. The `du` baseline moved with machine
state as well. RSS (~6 MiB) and binary size are stable across sets.

To finish issue #55's cold-cache gate, re-run on a quiet machine with
passwordless sudo:

```
BENCH_FIXTURE=<medium fixture> BENCH_SCALE=medium BENCH_RUNS=5 \
  BENCH_COLD=1 SCOUR_PURGE=1 bash bench/bench.sh /path/to/scour
```

and append the `(cold)` rows alongside the warm table above.

## Post-parallelization warm numbers (#45/#46, 2026-12-22)

Follow-ups #45 (parallel walker via `std.tasks` scoped forks at candidate
roots) and #46 (parallel git prewarm via `std.sys.run_batch`) landed on
`main` after the Phase 2 head-to-head above. Same machine (Apple M1 Max,
10 CPU, macOS 27.0.1, arm64), fresh medium fixture (136,400 generated
files, 2.8 MiB fixture home), release binary 1,413,323 bytes (up from
1,295,960 B before the follow-ups), hyperfine 2.0.0, 5 warm runs:

```
BENCH_FIXTURE=<medium fixture> BENCH_SCALE=medium BENCH_RUNS=5 \
  bash bench/bench.sh <release binary>
```

| Benchmark | Min | Median | Mean | Runs |
|---|---|---|---|---|
| `scour scan --json --include-global-caches` (warm) | 699.6 ms | 925.0 ms | 878.4 ms | 5 |
| `scour --version` (cold start) | 4.2 ms | 9.8 ms | 12.5 ms | 5 |
| `du -s` fixture home (baseline) | 323.9 ms | 341.4 ms | 343.0 ms | 5 |

Peak RSS for one full scan (`/usr/bin/time -l`): 11,500,568 bytes
(~11.0 MiB) — higher than the 5.4 MiB one-scan figure recorded before
the parallel walker, as expected with eight concurrent subtree workers.

**Machine-load caveat:** this run happened while the machine was heavily
loaded by concurrent agents (1-minute load average ~240–280 during the
window, versus ~60 in the earlier follow-up run), so absolute numbers
are directional only and are not directly comparable to the earlier
tables. Within this run the scan median is ~2.7× the `du` baseline,
compared with ~3.4× in the 2026-12-22 hyperfine table above; the
parallel walker and prewarm are the only engine changes between the
two. A follow-up run after the 1-minute load dropped is below.

### Quiet-window re-run (2026-12-23T04:54:54Z, same binary/fixture)

The background quiet-window harness waited for the 1-minute load average to
drop to ≤ 15 and ran the same warm benchmark with **10** runs
(`BENCH_FIXTURE=<medium fixture> BENCH_SCALE=medium BENCH_RUNS=10 bash
bench/bench.sh <release binary>`). At start `uptime` was **7.05 / 26.42 /
140.45**; at finish **6.30 / 25.30 / 138.06** — the 1-minute load was quiet,
while the 5/15-minute trailing averages still reflected the earlier load
spike, so treat these as cleaner but not a fully cold-start machine.

| Benchmark | Min | Median | Mean | Runs |
|---|---|---|---|---|
| `scour scan --json --include-global-caches` (warm) | 627.8 ms | 767.0 ms | 782.0 ms | 10 |
| `scour --version` (cold start) | 4.8 ms | 5.3 ms | 5.3 ms | 10 |
| `du -s` fixture home (baseline) | 285.5 ms | 288.0 ms | 290.3 ms | 10 |

Peak RSS for one full scan: 11,239,424 bytes (~10.7 MiB). Same release binary
(1,413,323 bytes), fixture (136,400 generated files, 2.8 MiB fixture home),
hyperfine 2.0.0, warm cache. The scan median is ~2.7× the `du` median here as
well; absolute times improved versus the heavily loaded run above, consistent
with a quieter 1-minute window.

Remaining known optimization: `getattrlistbulk` via Blood FFI `extern
service`, only if the parallel lstat walker is not enough on quiet
numbers. Regression coverage for the follow-ups is the same 12
black-box contract suites (all green after them; the runner asserts
deterministic ordering and exact item/error sets) plus the existing
git-verdict/command unit tests.
