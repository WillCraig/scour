# scour

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/WillCraig/scour)](https://github.com/WillCraig/scour/releases)

**Fast, safe, opinionated macOS disk cleanup for developers.** scour knows what Xcode `DerivedData`, `.xcresult` bundles, Swift `.build`, Rust `target/`, JS `node_modules` / `.next`, stale git worktrees, scratch clones, the generic per-app caches and logs in `~/Library`, and package-manager caches actually are — and it understands git state well enough to clean them without losing work.

It is built to be fast enough that scanning before cleaning is something you actually do.

## Speed

Measured with timed **dry runs** on 2026-12-27, on an **Apple Silicon MacBook Pro** (Will's Mac, `mo` = Mole 1.78.0):

| Run | scour | Mole (`mo`) | Speedup |
|---|---:|---:|---:|
| Full Mole-parity scan | **15–21 s** (two fair runs: 15.21 s, 20.91 s) | ~65 s | roughly 3–4× |
| Standard scan | **~4 s** | ~65 s | roughly 15× |

Full tables and methodology: [docs/BENCHMARKS.md](docs/BENCHMARKS.md) · [docs/MOLE-PARITY.md](docs/MOLE-PARITY.md).

## Install

Requirements: macOS 15+ on Apple Silicon.

**Homebrew** (builds from source; requires the Blood 0.0.28 toolchain and clang 16+, checked by the formula — see [docs/INSTALL.md](docs/INSTALL.md)):

```sh
brew install WillCraig/tap/scour
```

**Prebuilt arm64 binary** from the [v0.1.0 release](https://github.com/WillCraig/scour/releases/tag/v0.1.0): download `scour-v0.1.0-arm64-macos` and `SHA256SUMS`, verify with `shasum -a 256 -c SHA256SUMS`, then:

```sh
chmod +x scour-v0.1.0-arm64-macos
install -d "$HOME/.local/bin"
install -m 0755 scour-v0.1.0-arm64-macos "$HOME/.local/bin/scour"
```

The release binary is not notarized; if Gatekeeper quarantines it, remove the attribute with `xattr -d com.apple.quarantine "$HOME/.local/bin/scour"`.

The `v0.1.0` prebuilt predates the opt-in `--clear-simulators` flag described below — build from source for current `main`.

**From source**:

```sh
export PATH="$HOME/.blood/bin:$PATH"
(cd implementations/blood && blood build --release -o scour)
install -d "$HOME/.local/bin"
install -m 0755 implementations/blood/scour "$HOME/.local/bin/scour"
```

Put `$HOME/.local/bin` on your `PATH`, then verify:

```sh
scour --version
scour doctor
```

Shell completions, man page, and a report-only scheduled scan are in [packaging/](packaging/README.md).

## First run

scour is read-only unless you pass `--apply`:

```sh
scour scan --root ~/Developer      # report only
scour clean --root ~/Developer     # dry run by default — deletes nothing
```

Review the dry run and configure the paths you care about in `~/.config/scour/config.toml` (see [docs/SPEC.md](docs/SPEC.md)). Only pass `clean --apply` after reviewing what it would remove.

### Generic per-app caches and logs (opt-in)

The broad `~/Library` sweeps are never on by default. They need **both** opt-ins — naming the categories *and* enabling global scope (naming a category alone does not reach outside your roots):

```sh
scour scan --include-global-caches --category library-caches,library-logs,app-support-caches,dev-app-caches,dev-app-logs,apple-caches
scour clean --include-global-caches --category library-caches,library-logs,app-support-caches,dev-app-caches,dev-app-logs,apple-caches  # dry run; add --apply only after review
```

`library-caches`/`library-logs` cover per-app `~/Library/Caches/*` and `~/Library/Logs/*`; `app-support-caches` covers enumerated Electron app caches (Slack, VS Code, Discord, …); `dev-app-caches`/`dev-app-logs` cover Cursor, JetBrains, Zed, OpenCode, and Playwright MCP; `apple-caches` covers the Help, GeoServices, and CrashReporter buckets. Defaults are 14 days for caches and 30 days for logs (config `[age]`), and a cache whose app is currently running is refused. Every category, threshold, and path is enumerated in [docs/SPEC.md](docs/SPEC.md).

Other read-only commands worth trying: `scour analyze ~/Developer` (largest-paths tree), `scour status` (disk/memory/pressure), and `scour optimize` (named maintenance tasks such as `clear-font-caches`; dry-run by default, `--apply` to run — `scour optimize` lists them).

### Full simulator clear before an Xcode update

Clearing every simulator device and runtime is a separate, explicit opt-in (never a default, category, or config setting):

```sh
scour clean --clear-simulators            # dry run: device count, runtimes, CoreSimulator size; nothing deleted
scour clean --clear-simulators --apply    # simctl shutdown all → delete all → delete unavailable → runtime delete all
```

It calls `simctl` only (never `rm`), stops at the first error, reports before/after device count and CoreSimulator size, and never falls back to filesystem deletion.

## Safety by default

- `scour clean` is a **dry run by default**; it removes items only with `--apply`, and then it **moves them to Trash by default** (recoverable — reported as `trashed_bytes`, not freed). `--permanent` restores hard deletion. Git worktrees and simulator devices go through `git worktree remove` / `simctl delete`, because Trash cannot unregister them from their parent tools.
- Scans are **confined to the named roots**; known caches and out-of-root worktrees are included only with explicit `--include-global-caches`. `--apply` never deletes outside the named roots without it.
- **Protected paths** from `~/.config/scour/config.toml` are never touched (`doctor` warns loudly when none are configured).
- Whole checkouts (worktrees/scratch clones) with uncommitted or unpushed git work are never deleted; other in-repo items use a path-scoped check so git-tracked paths and non-ignored untracked files are never touched, while gitignored build output stays reclaimable even in a dirty repo. Checks run at scan time and again at deletion time, failing closed if git errors.
- Unknown-age items fail closed, and just-built DerivedData / `.build` / `target` output is not safe by default.
- The pnpm store is **prune-only** (`pnpm store prune`), never wholesale-deleted.
- Simulator devices are opt-in and only deletable when known-`Shutdown` and past the recency threshold; unknown state fails closed. The newest iOS DeviceSupport version is never deleted. Caches of running apps are refused.
- Symlinks are never followed when deleting, and mount points / APFS firmlinks are never crossed blindly. `~/Library/Developer/CoreDevice` (including paired-device `DeviceFS`) is protected belt-and-suspenders.
- scour never runs `sudo`. Operations that would need privilege are reported with the command you could run yourself, never executed.

## What it cleans

Inside project trees: `.xcresult` bundles, Swift `.build`, Rust `target/`, `node_modules`, `.next`, stale git worktrees, and scratch clones. By default at global scope: Xcode `DerivedData`, Homebrew/Cargo/npm and uv/pip caches, browser caches (including GoogleUpdater CRX/old files, old Chrome versions, and Crashpad reports), installers in Downloads/Desktop, plus report-only iOS backups, Time Machine local snapshots, and Docker Desktop/Colima footprints; the pnpm store is prune-only. Generic per-app caches and logs — `library-caches`, `library-logs`, `app-support-caches` (enumerated Electron apps), `dev-app-caches`/`dev-app-logs` (Cursor, JetBrains, Zed, OpenCode, Playwright MCP), and `apple-caches` (Help/GeoServices/CrashReporter) — plus `simulator`/`xctest-device`/`device-support`, `gradle-cache`/`maven-cache`/`bun-cache`, `orphan-leftover` (leftovers of uninstalled apps; bundle-id matches only, never an uninstaller), `trash`, and `package-manager-purge` (report-only would-reclaim entries for pnpm, Corepack, bun, pip, Go, gh, and npm — purge commands are reported, never run) are opt-in: 19 categories run by default, and the rest are discovered only when named with `--category` **and** global scope is enabled (`--include-global-caches`, config, or a root covering `$HOME`).

Every category, its exact paths, thresholds, and opt-in rules are enumerated in [docs/SPEC.md](docs/SPEC.md) and reconciled against Mole in [docs/MOLE-PARITY.md](docs/MOLE-PARITY.md).

## Window app

`apps/scour-menubar-blood/` is a Blood `pkg/ui` window app over the engine. It contains **no cleaning logic or deletion code** — it shells out to `scour`, renders its `schema_version: 1` JSON, shows a dry-run preview (unsafe items visible but locked), and asks for confirmation naming the exact items and byte total before calling `clean --apply` with a selection file. Clean runs stream live progress with a Cancel button, support launch-at-login via `SMAppService`, and post at most one completion notification (failures never fail the clean). Completed cleans write an app-local audit entry viewable in the window.

```sh
apps/scour-menubar-blood/build-app.sh   # builds engine + app, bundles engine helper, ad-hoc signs
open apps/scour-menubar-blood/.build/ScourMenuBar.app
```

Blood 0.0.28 has no macOS status-item (`MenuBarExtra`) API, so this is a regular window rather than a menu-bar extra. Issues #47–#49 cover streaming/Cancel, launch-at-login, and notifications; #50 tracks the upstream status-item API.

## Docs

- [**Spec**](docs/SPEC.md): CLI commands and flags, JSON schema, categories, and hard safety invariants.
- [**Install**](docs/INSTALL.md): local build, toolchain setup, and verification.
- [**Benchmarks**](docs/BENCHMARKS.md): head-to-head timings, peak RSS, binary size, and benchmark methodology.
- [**Mole parity**](docs/MOLE-PARITY.md): 2026-12-27 coverage reconciliation and timing comparison.
- [**Soak note**](docs/SOAK.md): overnight read-only real-tree soak (#56).
- [**Architecture**](docs/ARCHITECTURE.md) · [**Roadmap**](docs/ROADMAP.md) · [**Packaging**](packaging/README.md).
- [**TUI research**](docs/TUI-RESEARCH.md): mole-like terminal UI evaluation (Blood `pkg/tui` vs OpenTUI/Bubble Tea) and slice plan (#78). No TUI binary ships yet — the build is tracked in #82.

## License

[MIT](LICENSE) © 2026 Will Craig
