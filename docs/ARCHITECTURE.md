# scour Architecture

scour has two implementations that share one contract ([SPEC.md](SPEC.md)) and one test and benchmark harness.

```
                 ┌──────────────────────────────┐
                 │  bench/ shared harness       │
                 │  fixtures · contract tests   │
                 │  hyperfine benchmarks        │
                 └──────────────┬───────────────┘
                                │ same CLI + JSON contract
              ┌─────────────────┴─────────────────┐
              ▼                                   ▼
   implementations/swift-cpp (v1)      implementations/blood (v2)
   Swift 6 CLI + C++20 walker          pure Blood
```

## v1: `implementations/swift-cpp/`

**Goal:** a fast, correct macOS baseline that is also a usable daily driver, and the yardstick v2 is measured against.

### Swift 6 CLI and orchestration

- `ArgumentParser` for commands, flags, help, and usage errors.
- Config loading and validation (`config.toml`).
- Category discovery rules (marker files, known cache locations).
- Git safety checks: `git status --porcelain`, unpushed-commit detection, stash checks, worktree enumeration. Run with bounded concurrency and timeouts; failures mark items unsafe.
- JSON encoding (sorted, `schema_version: 1`) and the human-readable table.
- Apply mode: re-check guards, then delete without following symlinks; prefer the owning tool's cleanup command for caches and `git worktree remove` for worktrees.

### C++20 native directory walker

A small library that does the hot path: walking directory trees and totaling allocated sizes and file counts.

- Uses macOS `getattrlistbulk()` to fetch many directory entries and their attributes (type, allocated size, modification time, device id) per syscall, instead of one `readdir` + `lstat` pair per entry.
- Bounded thread pool sized to the machine's performance cores; work stealing across subdirectories.
- Never follows symlinks; fail-closed device boundary on `st_dev` (issue #30): missing/unknown device identity is excluded without counting or descending, cross-device entries/mounts/firmlinks are excluded and reported, newest-mtime ignores excluded entries, and CoreDevice/DeviceFS is explicitly protected and never walked.
- Returns per-subtree totals: allocated bytes, file count, newest modification time.

### Swift ↔ C++ boundary

- Preferred: Swift 6 C++ interoperability, importing the walker module directly.
- Fallback: a thin C ABI wrapper (`extern "C"`) if interop causes friction. The walker API stays small either way: `walk(path, options) -> { bytes, file_count, newest_mtime, errors }`.

### Build

- SwiftPM package with the C++ walker as a target; release builds with optimizations enabled.
- Output binary: `scour`.

## v1.2 menu bar layer: `apps/scour-menubar/`

A separate SwiftPM package (`MenuBarExtra`, macOS 13+) that talks to the engine **only as a subprocess** against `schema_version: 1`. It links no engine internals and contains no cleaning logic and no deletion code paths (grep-verifiable: no filesystem-removal calls in the app target); the sole deletion route is engine `clean --apply --selection-file` after a dry-run preview and a confirm sheet. Progress comes from the engine's `--progress` NDJSON stderr stream (SPEC "Progress stream"), throttled inside the C++ walker so it cannot measurably slow a scan. Clean selections are JSON files (SPEC "Selection") written to the app's support directory and kept as auditable artifacts; completion audits are assembled purely from engine deletion events plus the final JSON summary, persisted as JSONL, and posted as at most one notification per completed clean. Launch-at-login is `SMAppService` only — no daemon. Build the distributable bundle (app + bundled engine helper, ad-hoc signed by default) with `apps/scour-menubar/build-app.sh`.

Decisions settled for v1.2 (issue #12 plan D1–D5):

| # | Decision | Choice |
|---|---|---|
| D1 | Progress transport | NDJSON on **stderr**; stdout keeps the single final JSON document |
| D2 | Selection input | `--selection-file` JSON (`paths`/`categories`) plus repeatable `--path` |
| D3 | App shell | SwiftUI `MenuBarExtra` (window style) over `NSStatusItem` |
| D4 | Engine discovery | Panel override → bundled `Contents/Helpers/scour` → PATH search |
| D5 | Audit storage | App-local JSONL (`~/Library/Application Support/ScourMenuBar/audit.jsonl`) |

Doctor attention (S5) is presentation of existing `doctor --json` results: empty-protected-list and Full Disk Access problems drive the attention state (with a System Settings deep link for FDA); `simulator`/`category-locations` warnings are details-only so attention is never permanent noise.

## v2: `implementations/blood/`

**Goal:** remake scour in Blood once Blood's compiler and standard library ship, targeting the exact same CLI/JSON contract and safety invariants.

Blood's early tools (`bfd`, `bdu`, `bgrep`, `bjq`, `bawk`) suggest its sweet spot includes fast filesystem walking, disk-size tallying, and JSON output with no runtime dependencies, which fits scour well.

Open questions to settle once the compiler is available:

- Does Blood expose `getattrlistbulk` (or an equivalent fast directory API), threads, and process spawning for `git`?
- Is there TOML parsing, or should config use a simpler format adapter?
- How does it handle macOS APFS specifics (firmlinks, allocated vs apparent size)?

### What to compare

| Dimension | How |
|---|---|
| Binary size | Size of the release binary, stripped. |
| Cold start | `hyperfine` on `scour --version`. |
| Scan throughput | `hyperfine` on `scour scan --json` over the fixtures, cold and warm cache. |
| Memory (peak RSS) | `/usr/bin/time -l` during scans. |
| Correctness | Contract tests: identical JSON (ignoring tool metadata, timestamps, and reason wording) and identical safety decisions. |
| Code ergonomics | Lines of code, dependency count, build complexity, and subjective notes on readability. |

## Shared benchmark and verification harness: `bench/`

### Fixture generator

`bench/generate-fixtures` builds a **deterministic fake workspace** so neither v1 nor v2 is ever tested blind on a real `~/Developer`. It generates realistic trees, 100k+ files in total:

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

`bench/contract-tests` runs each implementation as a black box against the fixtures and checks:

- JSON validates against `schema_version: 1` and matches the expected item list (paths, categories, `safe`, sizes within tolerance for allocated-size differences).
- `clean` without `--apply` deletes nothing.
- `clean --apply` deletes exactly the safe items and nothing protected, dirty, unpushed, symlinked, or outside roots.
- Exit codes for usage and config errors.

Both implementations must pass before any timing comparison counts.

### Benchmark script

`bench/bench.sh` uses `hyperfine` to compare:

- **Cold cache** (purge the file cache between runs; requires elevated privileges or an equivalent approach noted in the script) vs **warm cache** scan times.
- `swift-cpp`, `blood` (once available), and baseline tools: `du` and `mo` where comparable.
- Small, medium, and large fixture sizes.

Results are recorded in `docs/BENCHMARKS.md` with machine, macOS version, fixture size, and command lines.
