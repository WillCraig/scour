# scour

**scour** is a fast, safe, opinionated macOS command-line tool for cleaning up developer disk junk. It targets the things that actually eat a Mac developer's disk: Xcode `DerivedData`, `.xcresult` bundles, Swift `.build`, Rust `target/`, JS `node_modules` / `.next`, stale git worktrees and scratch clones, and package-manager caches.

General-purpose cleaners like Mole cover a lot of ground (app uninstallers, browser caches, system tweaks). scour deliberately does less: it focuses on **dev workloads**, understands git state, and is built to be fast enough that scanning before cleaning is something you actually do.

> **Status: entirely Blood (2026-12-22).** The engine (`implementations/blood/`), fixture generator (`bench/benchtools/`), contract-test runner (`bench/runner/` — all 12 suites, cross-validated against the retired Swift engine), and window app (`apps/scour-menubar-blood/`, pkg/ui) are pure Blood 0.0.24. The Swift + C++ v1 implementation and SwiftUI app were retired after parity (same CLI/JSON contract, all suites green on both engines). See `docs/BENCHMARKS.md` for the head-to-head and `docs/BLOOD-CONVERSION-PLAN.md` for the conversion record.

## Why two implementations in one repo

| Version | Stack | Purpose |
|---|---|---|
| **v2 (current)** | Blood 0.0.24 | The only implementation. Pure Blood, no C++ walker (lstat-blocks accounting; parallel directory walk via `std.tasks` scoped forks, parallel git prewarm via `std.sys.run_batch`). |
| **v1 (retired)** | Swift 6 + C++20 | Optimized macOS baseline; deleted 2026-12-22 after the Blood port passed every contract suite against it. Preserved in git history. |

The Blood engine must satisfy the **exact same CLI contract** the v1 baseline satisfied, pass the **same black-box safety tests** on the **same fixture workspaces**. Head-to-head numbers are recorded in `docs/BENCHMARKS.md` (the initial sequential Blood port was ≈1.4× the C++ walker's time on the medium fixture with ~⅓ the peak RSS and faster cold start; parallel walker and git-prewarm follow-ups landed after that, with warm-cache re-measurements appended there).

## Planned repo layout

```
scour/
├── README.md
├── docs/
│   ├── SPEC.md            # CLI contract, JSON schema, categories, safety invariants
│   ├── ARCHITECTURE.md    # v1 Swift+C++ design, v2 Blood plan, shared harness
│   ├── ROADMAP.md         # Phases 0–3
│   └── BENCHMARKS.md      # (Phase 1/2) recorded timings and head-to-head report
├── implementations/
│   └── blood/             # pure Blood engine (+ fixture-seams entrypoint in fixture/)
├── apps/
│   └── scour-menubar-blood/  # Blood window app (pkg/ui; subprocess-only)
├── bench/
│   ├── fixtures/          # generated fake workspaces (git-ignored)
│   ├── generate-fixtures  # launcher for the Blood fixture generator
│   ├── benchtools/        # Blood fixture generator package
│   ├── runner/            # Blood contract-test runner (scourtest)
│   └── bench.sh           # hyperfine cold/warm cache comparisons
└── .gitignore
```

## Docs

- [**Spec**](docs/SPEC.md): CLI commands and flags, JSON output schema, target categories, and hard safety invariants.
- [**Architecture**](docs/ARCHITECTURE.md): how v1 (Swift + C++) and v2 (Blood) are built, plus the shared benchmark and verification harness.
- [**Roadmap**](docs/ROADMAP.md): phased plan from test harness to v1 baseline to the Blood port and polish.
- [**Soak note**](docs/SOAK.md): overnight read-only real-tree soak results (#56).
- [**Mole parity**](docs/MOLE-PARITY.md): epic #70 coverage reconciliation, fresh timings, and skipped/protected/report-only explanations.
- [**Packaging**](packaging/README.md): Homebrew formula (placeholder until first release), shell completions, man page, and a report-only scheduled-scan example.

## Safety at a glance

- `scour clean` is a **dry run by default**; it only removes items when passed `--apply`, and then it **moves them to Trash by default** (recoverable — reported as `trashed_bytes`, not freed, since the bytes occupy disk until Trash is emptied). Passing `--permanent` restores hard deletion. Git worktrees still go through `git worktree remove` and simulators through `simctl delete`, because Trash can't unregister them from their parent tools.
- Scans are **confined to the named roots** (`--root <dir>` or positional, e.g. `scour scan ~/Developer`); known caches/DerivedData and out-of-root worktrees are included only with the explicit `--include-global-caches` opt-in, and `--apply` never deletes outside the named roots without it.
- Protected paths from `~/.config/scour/config.toml` are never touched (and `doctor` warns loudly when none are configured).
- Whole checkouts (worktrees/scratch clones) with uncommitted or unpushed git work are never deleted; other in-repo items use a path-scoped check — git-tracked paths and directories containing tracked or non-ignored untracked files are never deleted, while gitignored build output stays reclaimable even in a dirty/unpushed repo — checked at scan time and again at deletion time, failing closed if git errors; unknown-age items (untrustworthy newest mtime) fail closed, and just-built DerivedData/`.build`/`target` output is not safe by default.
- The pnpm store is **prune-only** (`pnpm store prune`), never wholesale-deleted.
- v1.1 categories (simulator/XCTest devices, DeviceSupport, Gradle/Maven/Bun caches, per-app Library caches/logs) are **double opt-in** (`--category` + `--include-global-caches`) and never run by default; simulator devices must be known-`Shutdown` and past the recency threshold (unknown state fails closed, deletion via `simctl`), the newest DeviceSupport version is never deleted, and caches of running apps are refused.
- Symlinks are never followed when deleting, and mount points / APFS firmlinks are never crossed blindly.

## Window app (Blood)

`apps/scour-menubar-blood/` is a Blood `pkg/ui` window app layered over the engine. The engine remains the only brain: the app shells out to the built `scour` binary and renders its `schema_version: 1` JSON. It contains **no cleaning logic and no deletion code** — the only path to deletion is engine `clean --apply` with an explicit selection file, after a dry-run preview (unsafe items visible but locked) and a confirm step naming the exact items and byte total. Completions write an app-local audit entry (from engine deletion events) viewable in the window.

Blood 0.0.24 has no macOS status-item (`MenuBarExtra`) API, so this is a regular window instead of a menu bar extra — the one deliberate form-factor change from the retired SwiftUI app. Engine discovery order: panel override → bundled `Contents/Helpers/scour` → PATH search. Before enabling anything the app verifies `--version`, the v1.2 `--progress`/`--selection-file` capabilities, and `doctor --json` schema compatibility; a missing or mismatched engine leaves the app in a do-nothing state that says so plainly.

App follow-ups now landed (issues #47–#49): engine runs spawn without blocking the UI thread and stream `--progress` NDJSON into the window as it arrives, with a Cancel button that terminates only the engine subprocess; a launch-at-login toggle uses `SMAppService` (effective from the installed signed bundle, failures reported inline); and a completed clean posts at most one `ui.desktop` completion notification (partial failure gets an "incomplete" notice, cancelled cleans notify nothing, failed posts never fail the clean; the audit JSONL remains the record). The one remaining form-factor gap is the status item itself — Blood 0.0.24 has no menu-bar API (#50); bundled-app on-screen GUI verification is tracked in #41/#47/#48/#49.

Build and run (from the repo root):

```sh
apps/scour-menubar-blood/build-app.sh   # builds engine + app (release), bundles the engine as a helper, ad-hoc signs
open apps/scour-menubar-blood/.build/ScourMenuBar.app
```

## License

Private project. License TBD.
