# scour Roadmap

Each phase builds on the previous one. Safety and correctness come before speed claims.

## Phase 0: Shared harness

- [x] Deterministic fixture generator (`bench/generate-fixtures`) covering build artifacts, git states, symlinks, protected paths, and caches.
- [x] Black-box contract tests (`bench/contract-tests`) for the CLI, JSON schema, and safety invariants in [SPEC.md](SPEC.md).
- [x] `hyperfine` benchmark harness (`bench/bench.sh`) with cold and warm cache modes. (Cold mode needs passwordless `sudo purge`; see BENCHMARKS.md.)

**Done when:** the harness can generate fixtures and run contract tests against any `scour` binary.

## Phase 1: Optimized Swift + C++ v1 baseline

- [x] C++20 walker using `getattrlistbulk` and a bounded thread pool.
- [x] Swift 6 CLI: `scan`, `clean` (dry run by default, `--apply` to delete), `doctor`, flags, config, JSON output.
- [x] Git safety guards and protected paths.
- [x] Categories: build artifacts, git/agent hygiene, package caches.
- [x] Pass all contract tests on fixtures.
- [x] Record M-series baseline timings in `docs/BENCHMARKS.md`.
- [ ] Use it as a daily driver and judge the real experience.

**Done when:** v1 passes the contract tests, has recorded baseline timings, and is safe to run on the real `~/Developer`.

### Phase 1.5 (optional)

- [x] CoreSimulator pruning via `xcrun simctl` (`simulator` category, #4), opt-in, without counting `CoreDevice/DeviceFS` virtual sizes. Runtimes are report-only (named in device evidence, never items, never deleted); `gradle-cache` (`~/.gradle/caches`) ships alongside as a global opt-in cache.

## Phase 2: Blood v2 port

- [x] Port scour to Blood in `implementations/blood/` against the same contract. (2026-12-22)
- [x] Pass the same contract tests on the same fixtures. (all 12 suites, cross-validated against v1)
- [x] Head-to-head benchmark against v1: scan time (cold/warm), peak RSS, binary size, cold start, ergonomics.
- [x] Write the comparison report in `docs/BENCHMARKS.md`.

**Done when:** v2 passes the contract tests and the head-to-head report is recorded. ✅ (2026-12-22)

Conversion continued beyond the original Phase 2 scope — see
`docs/BLOOD-CONVERSION-PLAN.md`: bench harness converted to Blood
(fixture generator + all contract suites in `bench/runner/`), menu bar
app replaced with a Blood `pkg/ui` window app, mo-parity harness retired
(scorecard preserved), Swift/C++ deleted. Phase 3 (below) items that
predated the port (Homebrew tap, completions/man page, scheduled scan
report) remain future work.

## Phase 3: Polish

- [ ] Homebrew tap formula.
- [ ] Shell completions and man page.
- [ ] Optional scheduled scan report (e.g. a weekly summary of reclaimable space; report only, never auto-delete).
- [ ] Terminal UI (`scour-tui`, Blood `pkg/tui`, subprocess-only like the window app) — see [TUI-RESEARCH.md](TUI-RESEARCH.md) and issue #78 for the evaluation and slice plan (S0 spike → S1 scan/clean → analyze/status/doctor/optimize).
