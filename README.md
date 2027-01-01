# scour

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/WillCraig/scour)](https://github.com/WillCraig/scour/releases)

**Free up disk space on your Mac with one word.** Type `scour`, read a plain-English summary of what is safe to clean, press Enter, and the junk goes to the Trash. If you change your mind, put it back from the Trash or run `scour undo`.

scour knows developer leftovers — Xcode build files, Swift and Rust build folders, `node_modules`, Homebrew/npm/pip caches, browser caches, and old installers — and it refuses to touch documents, credentials, or projects with unsaved work.

## Speed

Measured with timed **dry runs** on 2026-12-27, on an **Apple Silicon MacBook Pro** (Will's Mac, `mo` = Mole 1.78.0):

| Run | scour | Mole (`mo`) | Speedup |
|---|---:|---:|---:|
| Full Mole-parity scan | **15–21 s** (two fair runs: 15.21 s, 20.91 s) | ~65 s | roughly 3–4× |
| Standard scan | **~4 s** | ~65 s | roughly 15× |

Full tables and methodology: [docs/BENCHMARKS.md](docs/BENCHMARKS.md) · [docs/MOLE-PARITY.md](docs/MOLE-PARITY.md).

## Install

Requirements: macOS 15+ on Apple Silicon.

**Homebrew** (builds from source; requires the Blood 0.0.30 toolchain and Apple Clang 17+, checked by the formula — see [docs/INSTALL.md](docs/INSTALL.md)):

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

You do not need a config file. Open Terminal and type:

```sh
scour
```

scour scans the usual project folders and known caches, shows two groups — **Safe to clean** and **Kept, because it may hold your work** — and asks once:

```
Move 6.8 GB to the Trash? [Y/n]
```

Press Enter to move those items to the Trash. Answer `n` to leave everything as it is. Space comes back when you empty the Trash.

```sh
scour --dry-run       # same summary, never changes anything
scour undo            # put back what the last run moved to the Trash
scour doctor          # permissions, git, and disk space
scour deep            # simulators, old worktrees, Docker/Colima (asks first)
```

Documents, Desktop files that are not installers, Pictures, Mail, Messages, Photos, Keychains, `~/.ssh`, and similar folders are never cleaned. Projects with unsaved or unpushed git work stay put.

`scour scan` is a dry-run preview. `scour clean --apply` still works for existing scripts. Every flag is listed by `scour help --all`. Details: [docs/SPEC.md](docs/SPEC.md).

Other read-only commands: `scour analyze ~/Developer` (largest-paths tree), `scour status` (disk and memory), and `scour optimize` (named maintenance tasks; dry-run by default).

### Full simulator clear before an Xcode update

Clearing every simulator device and runtime is a separate, explicit opt-in (never a default, category, or config setting):

```sh
scour clean --clear-simulators            # dry run: device count, runtimes, CoreSimulator size; nothing deleted
scour clean --clear-simulators --apply    # simctl shutdown all → delete all → delete unavailable → runtime delete all
```

It calls `simctl` only (never `rm`), stops at the first error, reports before/after device count and CoreSimulator size, and never falls back to filesystem deletion.

## Safety by default

- Plain `scour` asks once, then **moves items to Trash by default**. `--permanent` is the only path to hard deletion, and it asks you to type a confirmation. Git worktrees and simulator devices go through `git worktree remove` / `simctl delete`, because Trash cannot unregister them from their parent tools.
- `scour scan` and `scour clean` without `--apply` stay dry runs. Legacy `--root` still confines those commands unless `--include-global-caches` is given.
- **Built-in protected paths** apply even with no config file. Extra paths in `~/.config/scour/config.toml` are honored too.
- Whole checkouts (worktrees/scratch clones) with uncommitted or unpushed git work are never deleted; other in-repo items use a path-scoped check so git-tracked paths and non-ignored untracked files are never touched, while gitignored build output stays reclaimable even in a dirty repo. Checks run at scan time and again at deletion time, failing closed if git errors.
- Unknown-age items fail closed, and just-built DerivedData / `.build` / `target` output is not safe by default.
- The pnpm store is **prune-only** (`pnpm store prune`), never wholesale-deleted.
- Simulator devices are opt-in and only deletable when known-`Shutdown` and past the recency threshold; unknown state fails closed. The newest iOS DeviceSupport version is never deleted. Caches of running apps are refused.
- Symlinks are never followed when deleting, and mount points / APFS firmlinks are never crossed blindly. `~/Library/Developer/CoreDevice` (including paired-device `DeviceFS`) is protected belt-and-suspenders.
- scour never runs `sudo`. Operations that would need privilege are reported with the command you could run yourself, never executed.

## What it cleans

Plain `scour` cleans regenerable junk only: Xcode DerivedData, Swift `.build`, Rust `target/`, `node_modules`, `.next`, Homebrew/Cargo/npm/pip caches, browser caches, old installers, and per-app caches and logs that are old enough and whose apps are not running. Worktrees, scratch clones, simulators, and Docker/Colima data live under `scour deep`. The pnpm store is prune-only. iOS backups and Time Machine snapshots stay report-only.

Every category, its exact paths, thresholds, and opt-in rules are enumerated in [docs/SPEC.md](docs/SPEC.md) and reconciled against Mole in [docs/MOLE-PARITY.md](docs/MOLE-PARITY.md).

## Window app (paused)

**The menu-bar/window GUI is on hold.** CI no longer builds it, and we are not treating it as a supported install path until [#86](https://github.com/WillCraig/scour/issues/86) is done (CI provenance [#80](https://github.com/WillCraig/scour/issues/80), real menu-bar placement [#50](https://github.com/WillCraig/scour/issues/50), GUI verification [#41](https://github.com/WillCraig/scour/issues/41)). Use the CLI above for now.

Source for a future resumption remains in `apps/scour-menubar-blood/` (Blood `pkg/ui` shell over the engine subprocess — no deletion logic in the app). Blood 0.0.30 has no macOS status-item API, so today’s build is a regular window, not a menu-bar extra. Local build (unsupported):

```sh
apps/scour-menubar-blood/build-app.sh   # run `blood pkg fetch` in that dir first if deps are missing
open apps/scour-menubar-blood/.build/ScourMenuBar.app
```

## Docs

- [**Spec**](docs/SPEC.md): CLI commands and flags, JSON schema, categories, and hard safety invariants.
- [**Install**](docs/INSTALL.md): local build, toolchain setup, and verification.
- [**Benchmarks**](docs/BENCHMARKS.md): head-to-head timings, peak RSS, binary size, and benchmark methodology.
- [**Mole parity**](docs/MOLE-PARITY.md): 2026-12-27 coverage reconciliation and timing comparison.
- [**Soak note**](docs/SOAK.md): overnight read-only real-tree soak (#56).
- [**Architecture**](docs/ARCHITECTURE.md) · [**Roadmap**](docs/ROADMAP.md) · [**Packaging**](packaging/README.md).
- [**TUI research**](docs/TUI-RESEARCH.md): mole-like terminal UI evaluation (Blood `pkg/tui` vs OpenTUI/Bubble Tea) and slice plan (#78). `apps/scour-tui-blood` builds `scour-tui` (S1: scan, select, preview, Trash). It is not in the Homebrew formula or release artifacts yet (#82).

## License

[MIT](LICENSE) © 2026 Will Craig
