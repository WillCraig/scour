# scour

**scour** is a fast, safe, opinionated macOS command-line tool for cleaning up developer disk junk. It targets the things that actually eat a Mac developer's disk: Xcode `DerivedData`, `.xcresult` bundles, Swift `.build`, Rust `target/`, JS `node_modules` / `.next`, stale git worktrees and scratch clones, and package-manager caches.

General-purpose cleaners like Mole cover a lot of ground (app uninstallers, browser caches, system tweaks). scour deliberately does less: it focuses on **dev workloads**, understands git state, and is built to be fast enough that scanning before cleaning is something you actually do.

> **Status: Phase 0 & 1 implemented.** The shared fixture/contract-test/benchmark harness (`bench/`) and the Swift + C++ v1 baseline (`implementations/swift-cpp/`) are in place; see `docs/BENCHMARKS.md` for timings and `bench/contract-tests` for the safety proof. The Blood v2 rewrite (Phase 2) is blocked on the Blood compiler release.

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

- `scour clean` is a **dry run by default**; it only deletes when passed `--apply`.
- Scans are **confined to the named roots** (`--root <dir>` or positional, e.g. `scour scan ~/Developer`); known caches/DerivedData and out-of-root worktrees are included only with the explicit `--include-global-caches` opt-in, and `--apply` never deletes outside the named roots without it.
- Protected paths from `~/.config/scour/config.toml` are never touched (and `doctor` warns loudly when none are configured).
- Nothing with uncommitted or unpushed git work is ever deleted; unknown-age items (untrustworthy newest mtime) fail closed, and just-built DerivedData/`.build`/`target` output is not safe by default.
- The pnpm store is **prune-only** (`pnpm store prune`), never wholesale-deleted.
- Symlinks are never followed when deleting, and mount points / APFS firmlinks are never crossed blindly.

## License

Private project. License TBD.
