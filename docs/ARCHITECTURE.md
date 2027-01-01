# scour Architecture

scour is implemented in pure Blood ([SPEC.md](SPEC.md) contract) with one
test and benchmark harness. The Swift + C++ v1 engine was retired on
2026-12-22 after the Blood port passed every contract suite against it
(see `docs/BLOOD-CONVERSION-PLAN.md`); it remains in git history.

```
                 ┌──────────────────────────────┐
                 │  bench/ shared harness       │
                 │  fixtures · contract tests   │
                 │  hyperfine benchmarks        │
                 └──────────────┬───────────────┘
                                │ CLI + JSON contract (schema_version 1)
                                ▼
                  implementations/blood (pure Blood)
                  + fixture-seams entrypoint (fixture/)
```

## Retired: v1 engine (`implementations/swift-cpp/`, Swift 6 + C++20)

Deleted 2026-12-22 at the end of the Blood conversion. It was the v1
baseline: Swift 6 CLI/orchestration (ArgumentParser, config, git guards,
JSON) over a C++20 `getattrlistbulk` parallel walker. The Blood engine
was cross-validated against it suite-by-suite (every Blood contract
suite also passes against the v1 binary via `scourtest`), and the
head-to-head numbers are in `docs/BENCHMARKS.md`. Restore from git
history if ever needed.

## Window app layer: `apps/scour-menubar-blood/` (paused)

**Status:** Not built in CI and not offered as a supported interface until
[#86](https://github.com/WillCraig/scour/issues/86). The package remains as
reference code for a future menu-bar or window GUI over the same subprocess
contract.

A Blood `pkg/ui` window app that talks to the engine **only as a
subprocess** against `schema_version: 1`. It links no engine internals
and contains no cleaning logic and no deletion code paths (grep-verifiable:
no filesystem-removal calls in the app package); the sole deletion route
is engine `clean --apply --selection-file` after a dry-run preview and a
confirm step naming the exact items and counted bytes. Clean selections
are JSON files (SPEC "Selection") written to the app's support directory
and kept as auditable artifacts; completion audits are assembled purely
from engine deletion events plus the final JSON summary and persisted as
JSONL. Build the distributable bundle (app + bundled engine helper,
ad-hoc signed by default) with `apps/scour-menubar-blood/build-app.sh`.

Decisions carried over from v1.2 (issue #12 plan D1–D5), with D3 changed
by the Blood conversion:

| # | Decision | Choice |
|---|---|---|
| D1 | Progress transport | NDJSON on **stderr**; stdout keeps the single final JSON document |
| D2 | Selection input | `--selection-file` JSON (`paths`/`categories`) plus repeatable `--path` |
| D3 | App shell | Blood `pkg/ui` window app (Blood 0.0.30 has no status-item API; the retired SwiftUI app used `MenuBarExtra`) |
| D4 | Engine discovery | Panel override → bundled `Contents/Helpers/scour` → PATH search |
| D5 | Audit storage | App-local JSONL (`~/Library/Application Support/ScourMenuBar/audit.jsonl`) |

Doctor attention is presentation of existing `doctor --json` results:
empty-protected-list and Full Disk Access problems drive the attention
state; `simulator`/`category-locations` warnings are details-only.

Engine runs are non-blocking and stream live progress (issue #47): the
engine subprocess is spawned via `std.sys.spawn_io` and polled from the
app's tick loop, `--progress` NDJSON events update the window as they
arrive, and Cancel terminates only the engine subprocess. The audit trail
is still assembled solely from engine-confirmed events and the final JSON
summary. Launch-at-login (issue #48) goes through `SMAppService` from the
installed signed bundle; the toggle reports failures inline instead of
failing silently. Clean completion notifications (issue #49) use
`ui.desktop` `Host.notify`: at most one per clean, an "incomplete" notice
on a non-cancelled partial failure, nothing for a cancelled clean, and a
failed post never fails the clean (the audit JSONL remains the record).
The remaining form-factor gap is upstream: Blood 0.0.30 has no status-item
API (#50). Bundled-app on-screen GUI verification is tracked in
#41/#47/#48/#49.

## v2: `implementations/blood/` (current, pure Blood)

The engine is a single Blood package (no C++): CLI + orchestration in
Blood, walker via `std.os.lstat` (`st_blocks` allocated accounting,
identical totals to the C++ walker's `ATTR_FILE_ALLOCSIZE` on APFS),
subprocesses via `std.sys.Process` (git/simctl/ps/tmutil/pmset/lsof/
diskutil; plutil only as a plist-parser fallback), JSON via hand-built
writers mirroring the v1 output byte-for-byte, plist reading via native
XML/binary parsers (`plist.blood`, #53) with `/usr/bin/plutil` kept as
last-resort fallback, and config via a hand parser mirroring the Swift
parser's errors exactly (the `toml` package was deliberately not
adopted). Cross-volume Trash moves go through `NSFileManager.trashItem`
via native FFI (#51). Test seams (`SCOUR_*` env overrides, device-id
overrides) are a Blood service with two layers: production `main`
provides the empty layer; the fixture entrypoint in `fixture/` provides
the env-backed layer (the Blood equivalent of Swift's
`-DSCOUR_TEST_SEAMS` compile gate).

Settled Blood questions from the original plan: process spawning and
timeouts exist (`std.sys.Process.run_status` with `timeout_ns`, and
`spawn_io` for the app's streaming runs); there is no `getattrlistbulk`
binding, so the walker uses `std.os.lstat` — directory walking is
parallelized via `std.tasks` scoped forks at candidate roots (#45) and
git prewarm runs in one `std.sys.run_batch` at CPU-count width (#46);
`getattrlistbulk` via FFI remains benchmark-driven future work (see
BENCHMARKS). `status` probes use native FFI (`statfs`, `sysctl`,
`mach_host_self`/`host_statistics64`, `getloadavg`, Objective-C
`NSProcessInfo.thermalState`) with the earlier subprocess paths kept as
fail-soft fallbacks; volume names/battery still come from `diskutil`/
`pmset`.

### Recorded head-to-head (vs retired v1)

See `docs/BENCHMARKS.md` (2026-12-22 section): the initial sequential
Blood port was ≈1.4× v1 time, ≈⅓ peak RSS, faster cold start, larger
binary; the post-parallelization warm-cache re-measurement is appended
there. All 12 contract suites pass on the Blood engine (suites were
cross-validated during the port).

## Shared benchmark and verification harness: `bench/`

### Fixture generator

`bench/generate-fixtures` builds a **deterministic fake workspace** so the engine is never tested blind on a real `~/Developer`. It generates realistic trees, 100k+ files in total:

- Mock `DerivedData` project folders with many small build products.
- Swift `.build`, Rust `target/` (with `Cargo.toml`), `node_modules` (with `package.json`), and `.next`.
- Directories named `target` or `.build` **without** marker files, which must not be reported.
- Git repos and worktrees in every state: clean and pushed, dirty, untracked files, unpushed commits, stashed changes, no remote.
- Scratch clones under a mock `t3-runs`, old and recent.
- Symlinks: into protected paths, dangling, and loops.
- Protected paths matching a fixture config.
- Mock caches for Homebrew, Cargo, npm/pnpm, and uv/pip.

Seeded and reproducible; output goes to `bench/fixtures/` (git-ignored) and can be regenerated at any time.

### Contract test runner

`bench/runner` (`scourtest`, Blood) runs the binary under test as a black box against the fixtures and checks:

- JSON validates against `schema_version: 1` and matches the expected item list (paths, categories, `safe`, sizes within tolerance for allocated-size differences).
- `clean` without `--apply` deletes nothing.
- `clean --apply` deletes exactly the safe items and nothing protected, dirty, unpushed, symlinked, or outside roots.
- Exit codes for usage and config errors.

During the conversion every suite was cross-validated against both engines before the Python suite was deleted; CI now gates the Blood binary on all suites.

### Benchmark script

`bench/bench.sh` uses `hyperfine` to compare:

- **Cold cache** (purge the file cache between runs; requires elevated privileges or an equivalent approach noted in the script) vs **warm cache** scan times.
- the Blood binary (pass its path as `$1`) and baseline tools: `du` where comparable.
- Small, medium, and large fixture sizes.

Results are recorded in `docs/BENCHMARKS.md` with machine, macOS version, fixture size, and command lines.
