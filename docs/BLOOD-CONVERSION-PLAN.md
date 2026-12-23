# Blood conversion plan

Goal: convert **scour entirely to Blood** (compiler 0.0.19, `~/.blood/bin/blood`)
— engine, menu bar app, and bench tooling — with **no contract or safety
behavior change**: same CLI, same `schema_version: 1` JSON, same exit codes,
same fail-closed guards ([SPEC.md](SPEC.md) is normative; Swift stays as the
reference implementation until parity is proven, then it is deleted).

- Plan date: 2026-12-22
- Branch: `scour/blood-conversion`
- **Status: executed 2026-12-22; follow-ups landed same day.** Engine
  ported with full contract parity (all 12 suites cross-validated against
  the retired Swift engine before deletion), bench generator + runner
  converted to Blood, menu bar app replaced with a Blood `pkg/ui` window
  app (no status-item API in Blood 0.0.19; #50 tracks upstream), mo-parity
  harness retired (scorecard preserved), Swift/C++ deleted, CI is
  Blood-only. Follow-ups since the port: parallel walker via scoped forks
  (#45), parallel git prewarm via `run_batch` (#46), window-app live
  progress streaming + cancel (#47), launch-at-login via SMAppService
  (#48), clean-completion notifications (#49), cross-volume Trash (#51),
  native plist/status FFI (#53/#54), packaging extras (#57). Remaining
  known gaps: no status-item API upstream (#50); `getattrlistbulk` FFI is
  benchmark-driven future work; genuine cold-cache benchmark numbers are
  blocked on passwordless sudo (#55); multi-day daily-driver soak is
  ongoing (#56); fake-simctl/fake-ps fixture doubles are still generated
  Python scripts (fixture content, not product code).
- Toolchain: blood 0.0.19 (`#54f5e63e`)

## Inventory (what exists today)

| Area | Code | Size | Role |
|---|---|---|---|
| Engine v1 | `implementations/swift-cpp/` Swift 6 | ~5,200 LOC, 19 files | CLI, discovery, safety, git, JSON |
| Walker v1 | `implementations/swift-cpp/Sources/Walker/` C++20 | ~550 LOC | `getattrlistbulk` parallel walker |
| Menu bar v1.2 | `apps/scour-menubar/` SwiftUI | ~3,100 LOC + tests | `MenuBarExtra` shell over engine subprocess |
| Fixtures | `bench/generate-fixtures` Python | ~715 LOC | deterministic fake workspaces |
| Contract tests | `bench/contract-tests*` Python | ~5,600 LOC (12 suites) | black-box safety proof |
| Bench | `bench/bench.sh`, `bench/mo-parity/` Python | ~2,600 LOC | hyperfine + Mole parity |

`implementations/blood/` is an empty placeholder (`.gitkeep`) — the Phase 2
slot in [ROADMAP.md](ROADMAP.md), now unblocked.

## Principles

1. **Contract first.** `docs/SPEC.md` does not change. The Blood binary must
   pass the same contract suites against the same fixtures before any Swift
   is deleted. Implementation string in JSON becomes `"blood"`.
2. **Fail-closed parity, not just happy-path parity.** Every guard in the
   Swift code has a Blood counterpart with the same semantics: protected
   paths, narrow/full git guards, symlink/mount/device boundaries,
   containment families, deletion-time re-checks, unknown age/state.
3. **Test seams stay compile-gated, Blood-style.** Swift gates `SCOUR_*` env
   overrides behind `-DSCOUR_TEST_SEAMS` so production ignores them. Blood
   has no `cfg`; instead the seam is a **service with two layers**: the
   production entry provides a layer that returns nothing, the test entry
   (separate package entrypoint, built only for contract tests) provides the
   env-backed layer. Same guarantee, idiomatic wiring.
4. **Incremental and always-green-ish.** Each phase lands as its own commit
   on `scour/blood-conversion`, pushed early. Swift is deleted only in the
   final phase, after Blood passes everything Swift passed.
5. **No new dependencies by default.** Prefer Blood std (`std.sys.Fs`,
   `std.os.lstat`, `std.sys.Process`, `std.json`, `std.time`). The `toml`
   package is *not* adopted: the Swift config parser has bespoke error
   messages and loose-value validation the contract tests assert on, so the
   Blood parser mirrors it line-for-line instead.

## Known std gaps and decisions

| Need | Swift v1 | Blood v2 decision |
|---|---|---|
| Allocated size | `getattrlistbulk` `ATTR_FILE_ALLOCSIZE`, `lstat` fallback | `std.os.lstat` → `std.sys.stat_blocks` × 512 (identical accounting; contract tests assert `st_blocks*512`). Parallelism via `std.tasks` scope/`par_map` from day one where cheap; `getattrlistbulk` FFI only if benchmarks demand it. |
| Directory walk | C++ thread pool | `std.sys.Fs.list` + explicit stack; parallel sibling walks via tasks in a later step. Semantics (device boundary, `.git` mtime exclusion, symlink leaves) copied exactly. |
| Trash | `FileManager.trashItem` (prod) / rename-to-`$HOME/.Trash` (seam) | Rename into `$HOME/.Trash` with ` name 2` collision suffix (the seam behavior, which is also what `trashItem` does modulo Finder extras). Cross-volume items that cannot rename fail closed as `failed`, never silently hard-deleted. `objc` package interop is a stretch goal, not a Phase 1 requirement. |
| Plist reading (Info.plist ×3 uses) | `PropertyListSerialization` | Shell out to `/usr/bin/plutil -convert json -o - <path>` and parse with `std.json`. Handles XML (fixtures, MobileSync) and binary (real `.app` bundles). Only used where Swift used it: iOS backup metadata, orphan inventory, simulator `device.plist` corroboration. |
| Running apps | `NSWorkspace` + `ps` table | `ps` table + the enumerated `RunningAppMapping` only (the `ps` path already covers real detection; `NSWorkspace` bundle-id lookups for browsers/orphans are replaced by the same mapped-token check against `ps`, which the Swift code already falls back to). |
| `simctl` JSON, `tmutil`, `git`, `pmset`, `lsof` | subprocess, timeouts | `std.sys.Process.run_status` with `timeout_ns`, mapping timeout/nonzero to the same fail-closed verdicts. |
| statfs / volumes / memory / thermal | `statfs`, Mach VM stats, `ProcessInfo`, sysctl | `std.os` equivalents where available; `statfs` via FFI or `df`-free fallback — status values are informational, but shapes/exit codes must match. Thermal: report only if an API exposes it, never fake it (SPEC rule). |
| TOML config | hand parser, bespoke errors | hand parser mirroring Swift exactly (same sections, keys, duplicate-key and malformed errors, comment stripping, multi-line arrays). |

## Phases

### Phase 0 — toolchain probes (throwaway, in `/tmp`)
- `blood new/check/test/build/run` loop works offline; `main -> u8` exit codes.
- `lstat` blocks/mtime/dev/mode; `Fs.list`; spawn+timeout+pipe capture;
  `std.json` decode for selection/simctl; RFC3339 format/parse; sort order.
- **Gate:** a probe binary prints correct blocks/mtime for a known file and
  runs `git --version` with a timeout.

### Phase 1 — engine skeleton + core scan/clean (`implementations/blood/`)
Package layout mirrors the Swift module split, one Blood file per Swift file:

```
implementations/blood/
  package.blood            # engine package (entry scour.main)
  src/paths.blood          # ScourPaths: normalize/absolutize/inside/lstat kinds
  src/config.blood         # ScourConfig + parser (Swift-exact errors)
  src/categories.blood     # Category enum, default order/flags, display reasons
  src/walker.blood         # WalkStats: bytes/files/newest/excluded, device seam
  src/mountguard.blood     # CoreDevice, device probes, exclusions
  src/runner.blood         # subprocess with timeout (git/simctl/ps/...)
  src/seams.blood          # seam service: Live (empty) vs Fixture (env) layers
  src/discovery.blood      # scanRoot + known locations + v1.1 scans
  src/gitguard.blood       # full + narrow guards, enclosing repos
  src/safety.blood         # SafetyEvaluator incl. caches and prewarm
  src/v11.blood            # simctl oracle, running-apps, DeviceSupport, UDID
  src/browser.blood        # browser caches, trash/installer rules
  src/backups.blood        # iOS backups + TM snapshots (report-only)
  src/orphans.blood        # orphan inventory/evaluate
  src/jsonout.blood        # scan/doctor/analyze/status/optimize JSON writers
  src/progress.blood       # --progress NDJSON reporter (stderr)
  src/selection.blood      # selection file parsing/validation
  src/human.blood          # human table + byte formatting
  src/analyze.blood        # analyze tree
  src/optimize.blood       # optimize tasks
  src/status.blood         # status readout (bounded collectItems reuse)
  src/main.blood           # arg parsing, collectItems, clean apply, doctor
  testmain/                # fixture-seams entrypoint package (contract tests)
```

Build order inside the phase (each step compiles/tests before the next):
paths+config → walker+mountguard → runner+gitguard → discovery (root-local
categories) → safety (without v1.1 oracles) → scan/clean JSON+human →
`bench/contract-tests` core suite green → progress/selection → v1.1
categories (simulator/DeviceSupport/library/browser/trash/installer/
orphans/backups) → analyze → optimize → status → all 12 contract suites green.

**Gate:** all `bench/contract-tests*` pass against the Blood binary built
with seams; `blood test` unit tests cover paths/config/human-format/UDID/
version parsing.

### Phase 2 — parity hardening + benchmarks
- `blood lint` clean; `blood test` (incl. `--asan` smoke run).
- `bench/bench.sh` gains a `blood` entry; record cold/warm timings, RSS,
  binary size vs v1 in `docs/BENCHMARKS.md` (Phase 2 report).
- Walker parallelism: parallel directory tasks if sequential loses badly;
  `getattrlistbulk` FFI only with benchmark evidence.
- **Gate:** head-to-head numbers recorded, no correctness regressions.

### Phase 3 — bench tooling to Blood
- `bench/generate-fixtures` → Blood program (`benchtools` package):
  byte-identical fixture trees (same seed/layout) or regenerated manifest
  diff explained; contract suites must pass on Blood-generated fixtures.
- `bench/contract-tests*` → Blood test runner invoking the binary as a
  subprocess with the same assertions; `bench.sh` → Blood or thin shell
  shim around hyperfine (hyperfine itself stays external).
- `bench/mo-parity` (Python) → Blood program or retired with its report
  preserved under `docs/`.
- **Gate:** `bench/` contains no Python/shell project code (generated
  fixture output excepted); CI runs the Blood suites.

### Phase 4 — menu bar app to Blood
Blood `pkg/ui` provides windowed desktop apps, **not** a `MenuBarExtra`
status item; there is no menu-bar API in 0.0.19. Decision gate at entry to
this phase, options in order of preference:
1. Blood `ui` desktop window app implementing the same flow (scan preview →
   confirm → `clean --apply --selection-file`, audit history, doctor
   attention) — loses the menu-bar placement, keeps all safety semantics
   (still subprocess-only, zero deletion code in the app).
2. Blood `tui` app if a windowed app proves impractical.
The SwiftUI app is deleted only when its replacement passes equivalent
flow tests. Engine contract is unchanged either way (app is a subprocess
client of `schema_version: 1`).

### Phase 5 — delete Swift/C++, docs, CI
- Remove `implementations/swift-cpp/`, `apps/scour-menubar/` (Swift),
  SwiftPM caches from CI.
- CI: build Blood engine (prod + seams entries), run Blood contract
  suites, `blood test/lint`, app tests if Phase 4 ships tests.
- Update `README.md`, `docs/ARCHITECTURE.md`, `docs/ROADMAP.md` (Phase 2
  done; v1 Swift baseline described as retired reference), `docs/SPEC.md`
  implementation string `"blood"`, `docs/INSTALL.md`.
- **Gate:** `git grep` finds no `.swift`/`.cpp`/`.py` project code; full
  suite green on a clean checkout.

## Risks

- **Ownership/effects friction** will dominate porting time more than
  algorithms; mitigated by following the Swift module split and keeping
  functions small with explicit `needs { std.sys.Fs, std.os.Libc,
  std.sys.Process, std.sys.Env, std.sys.Clock }` at the root only.
- **`str` is UTF-8-checked**: paths with non-UTF8 bytes (possible in
  fixtures/other homes) need `OsPath`/bytes paths where Swift used
  `String`. Fixtures are UTF-8; anything non-UTF8 must fail closed, never
  lossy-convert into a deletable path.
- **Exit-code/output slippage** (help text, usage errors, human tables) is
  asserted byte-ish by contract tests — port strings verbatim.
- **Simctl/ps seams** change process invocation shape (`SCOUR_SIMCTL`
  invoked without the `simctl` prefix in Swift; keep exactly).

## Done when

- `blood build` release binary passes all contract suites (seams build)
  and `blood test`/`blood lint` are clean.
- No Swift, C++, Python, or shell project code remains (`bench.sh` shim
  and CI YAML excepted as infrastructure).
- Benchmarks recorded; docs describe Blood as the only implementation.
