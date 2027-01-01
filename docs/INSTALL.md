# Installing scour locally

This page covers installing scour on a Mac — Homebrew, prebuilt release binary, or building from source — and putting the `scour` CLI on your `PATH`.

## Install from Homebrew

```sh
brew install WillCraig/tap/scour
```

The tap formula builds from source, so it needs the Blood 0.0.30 toolchain and Apple Clang 17+ (see Requirements below); it checks for both and fails with instructions if either is missing.

## Install a release binary

Prebuilt arm64 binaries are attached to [GitHub releases](https://github.com/WillCraig/scour/releases) (v0.1.0 and later). Download the binary and `SHA256SUMS`, verify, and install:

```sh
shasum -a 256 -c SHA256SUMS
chmod +x scour-v0.1.0-arm64-macos
install -d "$HOME/.local/bin"
install -m 0755 scour-v0.1.0-arm64-macos "$HOME/.local/bin/scour"
```

Release binaries are ad-hoc signed, not Developer ID signed or notarized; if Gatekeeper quarantines the download, remove the attribute with `xattr -d com.apple.quarantine "$HOME/.local/bin/scour"` (or build from source).

## Requirements

- macOS 15 or later on Apple Silicon (the Blood engine is macOS-only).
- The Blood 0.0.30 toolchain: `curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh && sh install.sh`, then `blood toolchain install 0.0.30 && blood toolchain default 0.0.30`. Add `$HOME/.blood/bin` to `PATH`.
- Apple Clang 17+ (Xcode 16.3+ / current Command Line Tools). Blood 0.0.30 requires this on Apple Silicon.
- `git` on `PATH` for git-aware guards (`git-worktree`, `scratch-clone`). `scour doctor` checks this.
- No sudo is needed to build or install the CLI into your home directory. scour never invokes sudo at runtime either.

## Build the CLI

From the repository root:

```sh
export PATH="$HOME/.blood/bin:$PATH"
(cd implementations/blood && blood build --release -o scour)
```

Run it straight from the build output if you just want to try it:

```sh
implementations/blood/scour --version
```

## Install to `~/.local/bin` and add it to `PATH`

A per-user install needs no administrator privileges:

```sh
install -d "$HOME/.local/bin"
install -m 0755 implementations/blood/scour "$HOME/.local/bin/scour"
```

Add `~/.local/bin` to your `PATH` for zsh (the default macOS shell). Put the `export` in `~/.zprofile` for login shells (recommended), or `~/.zshrc` if you prefer interactive-shell-only configuration:

```sh
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zprofile
```

Open a new terminal, or reload the file in the current one:

```sh
source ~/.zprofile
```

Verify the install:

```sh
command -v scour     # should print /Users/<you>/.local/bin/scour
scour --version
scour doctor          # environment/config/git/disk checks; read-only
```

If you prefer a system-wide location such as `/usr/local/bin`, copy the binary there yourself with `sudo install -m 0755 ... /usr/local/bin/scour`. That is a one-time install choice you make in your shell; scour itself never requires or runs sudo.

### Config and safe first run

scour uses `~/.config/scour/config.toml` if present and falls back to defaults when it is missing; it never creates the file for you. See the Configuration section of [SPEC.md](SPEC.md) for the schema. `scour doctor` warns loudly when the protected list is empty.

Start read-only:

```sh
scour scan --root ~/Developer      # report only
scour clean --root ~/Developer     # dry run by default; deletes nothing without --apply
```

Only pass `clean --apply` after reviewing the dry-run output and configuring `protected` paths you care about. `clean` is dry-run by default, refuses symlinks/unknown-age items/dirty or unpushed git state, and never deletes outside the named roots unless you explicitly opt into global scope.

## Menu bar / window app (paused)

The Blood window app in `apps/scour-menubar-blood/` is **not a supported install path** right now. Work to finish it is tracked in [#86](https://github.com/WillCraig/scour/issues/86) (blocked on CI package fetch [#80](https://github.com/WillCraig/scour/issues/80), Blood status-item API [#50](https://github.com/WillCraig/scour/issues/50), and GUI verification [#41](https://github.com/WillCraig/scour/issues/41)). Prefer the CLI for scans and cleans.

If you are experimenting locally: `cd apps/scour-menubar-blood && blood pkg fetch`, then `build-app.sh` bundles the engine helper into `ScourMenuBar.app` (ad-hoc signed only; no notarization). Blood 0.0.30 has no menu-bar status-item API — the app is a regular window.

## Local verification and CI

CI runs on GitHub-hosted macOS runners via `.github/workflows/ci.yml` (Blood job). It installs Blood 0.0.30, runs `blood check/test/lint` for the engine, fixture entrypoint, bench tools, contract runner, and TUI (`apps/scour-tui-blood/`); the window app (`apps/scour-menubar-blood/`) is **out of CI** until [#86](https://github.com/WillCraig/scour/issues/86). CI builds the production engine plus the fixture-seams entrypoint (`implementations/blood/fixture/`, the Blood equivalent of Swift's `-DSCOUR_TEST_SEAMS` compile gate — production ignores `SCOUR_*` fixture env vars), and runs all black-box contract suites through the Blood `scourtest` runner with `SCOUR_BIN` pointed at the fixture-seams binary. It uses no signing certificates, secrets, releases, or Homebrew publishing.

Run the same core checks locally from the repo root:

```sh
export PATH="$HOME/.blood/bin:$PATH"
(cd implementations/blood && blood check && blood test && blood lint)
(cd implementations/blood && blood build --release -o /tmp/scour-blood)
(cd implementations/blood/fixture && blood build --release -o /tmp/scour-blood-fixture)
(cd bench/runner && blood build --release -o /tmp/scourtest)
for suite in main 05 06 07 08 09 10 13 14; do SCOUR_BIN=/tmp/scour-blood-fixture /tmp/scourtest $suite; done
SCOUR_BIN=/tmp/scour-blood-fixture /tmp/scourtest 11 --production-binary /tmp/scour-blood
SCOUR_BIN=/tmp/scour-blood-fixture /tmp/scourtest 12 --production-binary /tmp/scour-blood
# Window app tests omitted until #86 — locally: (cd apps/scour-menubar-blood && blood pkg fetch && blood test)
```

Production releases omit the fixture entrypoint, so the fixture environment variables are ignored. Suites accept `--binary PATH` as an alternative to `SCOUR_BIN` (via the runner's own `--binary`). They never need `sudo` and never apply changes against real paths.
