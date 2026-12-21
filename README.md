# scour

**scour** is a fast, safe, opinionated macOS command-line tool for cleaning up developer disk junk. It targets the things that actually eat a Mac developer's disk: Xcode `DerivedData`, `.xcresult` bundles, Swift `.build`, Rust `target/`, JS `node_modules` / `.next`, stale git worktrees and scratch clones, and package-manager caches.

General-purpose cleaners like Mole cover a lot of ground (app uninstallers, browser caches, system tweaks). scour deliberately does less: it focuses on **dev workloads**, understands git state, and is built to be fast enough that scanning before cleaning is something you actually do.

> **Status: Phase 0 & 1 implemented, plus the v1.2 menu bar layer.** The shared fixture/contract-test/benchmark harness (`bench/`) and the Swift + C++ v1 baseline (`implementations/swift-cpp/`) are in place, and `apps/scour-menubar/` adds a thin SwiftUI menu bar app over the engine (progress streaming, preview → confirm → apply clean flow, audit history). See `docs/BENCHMARKS.md` for timings and `bench/contract-tests` for the safety proof. The Blood v2 rewrite (Phase 2) is blocked on the Blood compiler release.

## Why two implementations in one repo

| Version | Stack | Purpose |
|---|---|---|
| **v1** | Swift 6 + C++20 | Optimized macOS baseline. Usable as a daily driver right away, and the speed yardstick. |
| **v2** | Blood | Remake once the Blood compiler and standard library are released. Benchmarked head-to-head against v1. |

Both implementations must satisfy the **exact same CLI contract**, pass the **same black-box safety tests** on the **same fixture workspaces**, and run through the **same `hyperfine` timing suite**. That makes the comparison fair: same inputs, same outputs, same machine, same measurements.

Well-tuned C++ on macOS (using `getattrlistbulk` and parallel walking) sits close to the APFS syscall ceiling, so v1 is a serious baseline rather than a strawman. The interesting question for v2 is whether a v0.1 systems language can match optimized C++ on real disk I/O while being cleaner to write.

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
│   ├── swift-cpp/         # v1: Swift CLI + C++20 directory walker
│   │   ├── Sources/
│   │   └── cpp/walker/
│   └── blood/             # v2: pure Blood port (once the compiler ships)
├── apps/
│   └── scour-menubar/     # v1.2 SwiftUI menu bar app (subprocess-only; no cleaning logic)
├── bench/
│   ├── fixtures/          # generated fake workspaces (git-ignored)
│   ├── generate-fixtures  # deterministic fixture generator
│   ├── contract-tests     # black-box CLI/JSON/safety tests
│   └── bench.sh           # hyperfine cold/warm cache comparisons
└── .gitignore
```

## Docs

- [**Spec**](docs/SPEC.md): CLI commands and flags, JSON output schema, target categories, and hard safety invariants.
- [**Architecture**](docs/ARCHITECTURE.md): how v1 (Swift + C++) and v2 (Blood) are built, plus the shared benchmark and verification harness.
- [**Roadmap**](docs/ROADMAP.md): phased plan from test harness to v1 baseline to the Blood port and polish.

## Safety at a glance

- `scour clean` is a **dry run by default**; it only removes items when passed `--apply`, and then it **moves them to Trash by default** (recoverable — reported as `trashed_bytes`, not freed, since the bytes occupy disk until Trash is emptied). Passing `--permanent` restores hard deletion. Git worktrees still go through `git worktree remove` and simulators through `simctl delete`, because Trash can't unregister them from their parent tools.
- Scans are **confined to the named roots** (`--root <dir>` or positional, e.g. `scour scan ~/Developer`); known caches/DerivedData and out-of-root worktrees are included only with the explicit `--include-global-caches` opt-in, and `--apply` never deletes outside the named roots without it.
- Protected paths from `~/.config/scour/config.toml` are never touched (and `doctor` warns loudly when none are configured).
- Whole checkouts (worktrees/scratch clones) with uncommitted or unpushed git work are never deleted; other in-repo items use a path-scoped check — git-tracked paths and directories containing tracked or non-ignored untracked files are never deleted, while gitignored build output stays reclaimable even in a dirty/unpushed repo — checked at scan time and again at deletion time, failing closed if git errors; unknown-age items (untrustworthy newest mtime) fail closed, and just-built DerivedData/`.build`/`target` output is not safe by default.
- The pnpm store is **prune-only** (`pnpm store prune`), never wholesale-deleted.
- v1.1 categories (simulator/XCTest devices, DeviceSupport, Gradle/Maven/Bun caches, per-app Library caches/logs) are **double opt-in** (`--category` + `--include-global-caches`) and never run by default; simulator devices must be known-`Shutdown` and past the recency threshold (unknown state fails closed, deletion via `simctl`), the newest DeviceSupport version is never deleted, and caches of running apps are refused.
- Symlinks are never followed when deleting, and mount points / APFS firmlinks are never crossed blindly.

## Menu bar app (v1.2)

`apps/scour-menubar/` is a thin macOS menu bar app (SwiftUI `MenuBarExtra`, macOS 13+) layered over the engine. The engine remains the only brain: the app shells out to the built `scour` binary, streams its `--progress` NDJSON events, and renders its `schema_version: 1` JSON. It contains **no cleaning logic and no deletion code** — the only path to deletion is engine `clean --apply` with an explicit selection file, after a dry-run preview (unsafe items visible but locked) and a confirm sheet naming the exact items and byte total. Completions write an app-local audit entry (what was deleted/failed/skipped, per-engine events) viewable later in the panel, and post at most one notification per completed clean.

Build and run (from the repo root):

```sh
apps/scour-menubar/build-app.sh   # builds engine + app (release), bundles the engine as a helper, ad-hoc signs
open apps/scour-menubar/.build/ScourMenuBar.app
```

Or run unbundled for development: `swift run --package-path apps/scour-menubar` (set the engine path in the panel's Settings, or put `scour` on PATH). Engine discovery order: panel override → bundled `Contents/Helpers/scour` → PATH (`/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, …). Before enabling anything the app verifies `--version`, the v1.2 `--progress`/`--selection-file` capabilities, and `doctor --json` schema compatibility; a missing or mismatched engine leaves the app in a do-nothing state that says so plainly.

Panel essentials: disk-free + last-scan reclaimable in the status item, per-category sizes with the engine's verdict reasons, doctor attention banner (empty protected list, Full Disk Access — with a System Settings deep link; the app cannot grant FDA itself), engine-path override, and a launch-at-login toggle (`SMAppService`; needs the installed signed bundle). The category catalog mirrors the engine ids and opt-in state exactly: global-scope opt-in (`--include-global-caches`) is separate from category selection, v1.1 opt-in categories and `orphan-leftover` require both (double opt-in), Trash is default-off and requires an explicit positive age rule (`--category trash` + `--older-than N > 0`), and report-only categories (`ios-backup`, `time-machine-snapshot`) show counts/sizes but are never selectable or deletable. The same category/scope/age flags are passed to scan, preview, selection re-check, and apply so a selection is always re-checked by the engine under the same rules; there is no uninstall UI.

Engine-side v1.2 additions live in `docs/SPEC.md`: `--progress` (NDJSON on stderr; stdout contract unchanged) and scriptable clean via `--selection-file`/`--path` with per-item deletion events usable as an audit trail. Dry-run remains the default and all existing guards apply unchanged.

## License

Private project. License TBD.
