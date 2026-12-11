# Benchmarks

Baseline timings for scour v1 (Swift + C++ walker), recorded on the Phase 0/1
fixture workspace. The Blood v2 head-to-head comparison will be appended
here in Phase 2.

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
scour scan --json --config <fixture>/config.toml --root <fixture>/home/Developer
scour --version
du -s <fixture>/home
```

## Results (warm cache, 10 runs)

| Benchmark | Min | Median | Mean | Runs |
|---|---|---|---|---|
| `scour scan --json` (full, medium fixture) | 717.2 ms | 727.7 ms | 753.6 ms | 10 |
| `scour --version` (cold start) | 8.3 ms | 8.4 ms | 8.5 ms | 10 |
| `du -s` fixture home (baseline) | 240.3 ms | 243.0 ms | 245.6 ms | 10 |

Peak RSS for one full scan (`/usr/bin/time -l`): 14,893,056 bytes (~14.2 MiB).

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

## Contract tests

`bench/contract-tests` against the v1 binary on generated fixtures:

- Phase A (medium fixture): CLI basics, JSON schema (`schema_version: 1`,
  summary/by-category sums, byte-order sorting), expected safe/unsafe item
  sets for every category and git state, markerless-directory absence,
  `--category`/`--older-than` filters, `doctor` schema, and dry-run
  invariance (nothing deleted, sentinel contents unchanged).
- Phase B (fresh small fixture): `clean --apply` deletes exactly the safe
  items (with `deleted: true`, `freed_bytes` consistent), prunes the clean
  worktree from its parent repo, and every protected / dirty / unpushed /
  stashed / no-remote / untracked / too-recent / symlinked item survives
  byte-for-byte, including symlink *targets*.

Latest run: **492 passed, 0 failed** (2026-12-11, M1 Max above).

## Contract interpretations recorded for v2

Points where SPEC.md left a choice, resolved fail-safe (always err toward
not deleting) and encoded in the contract tests. v2 must match these or
the SPEC must be amended first:

1. **Home resolution:** `$HOME` when set, else the passwd home. This is how
   fixtures (and any sandbox) point scour at a fake home. DerivedData and
   cache locations hang off this home; `--root` only governs project-local
   discovery under the roots.
2. **Age filtering:** an explicit `--older-than N` overrides per-category
   defaults and *excludes* younger items entirely. Category-default
   thresholds (git-worktree/scratch-clone, 14d) *include* too-recent items
   listed as `safe: false`. `filters.older_than_days` reports the explicit
   value, or 0 when none was given.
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
   `brew cleanup`/`pnpm store prune`/`uv cache prune` (SPEC allows either);
   this keeps `--apply` behavior identical on machines without those tools.
9. **Argument parsing** is hand-rolled (no ArgumentParser dependency) so the
   package builds offline with zero external dependencies; exit-code and
   unknown-flag/category semantics match SPEC.
