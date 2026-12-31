# Installing scour locally

This page covers installing scour on a Mac — Homebrew, prebuilt release binary, or building from source — and putting the `scour` CLI on your `PATH`.

## Install from Homebrew

```sh
brew install WillCraig/tap/scour
```

The tap formula builds from source, so it needs the Blood 0.0.28 toolchain and clang 16+ (see Requirements below); it checks for both and fails with instructions if either is missing.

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
- The Blood 0.0.28 toolchain: `curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh && sh install.sh`, then `blood toolchain install 0.0.28 && blood toolchain default 0.0.28`. Add `$HOME/.blood/bin` to `PATH`.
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

## Menu bar app (optional)

The Blood window app (`apps/scour-menubar-blood/`, pkg/ui) is a separate Blood package that shells out to the engine; it does not need `scour` on `PATH` when bundled, because the helper is placed at `ScourMenuBar.app/Contents/Helpers/scour`.

```sh
apps/scour-menubar-blood/build-app.sh   # release build, bundles the engine helper, ad-hoc signs
open apps/scour-menubar-blood/.build/ScourMenuBar.app
```

The default bundle is ad-hoc signed for local use only. There is no Developer ID signing, notarization, or public release pipeline in this slice. For unbundled development, build the app (`blood build` in `apps/scour-menubar-blood/`), point it at a built engine in its Engine path field, or have `scour` on `PATH`. Note: Blood 0.0.28 has no macOS status-item (menu bar) API, so the app is a regular window rather than a menu-bar-extra; the scan → preview → confirm → clean flow and audit history are unchanged.

## Local verification and CI

CI runs on GitHub-hosted macOS runners via `.github/workflows/ci.yml` (Blood job). It installs Blood 0.0.28, runs `blood check/test/lint` for the engine, fixture entrypoint, bench tools, contract runner, and menu bar app, builds the production engine plus the fixture-seams entrypoint (`implementations/blood/fixture/`, the Blood equivalent of Swift's `-DSCOUR_TEST_SEAMS` compile gate — production ignores `SCOUR_*` fixture env vars), and runs all black-box contract suites through the Blood `scourtest` runner with `SCOUR_BIN` pointed at the fixture-seams binary. It uses no signing certificates, secrets, releases, or Homebrew publishing.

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
(cd apps/scour-menubar-blood && blood test)
```

Production releases omit the fixture entrypoint, so the fixture environment variables are ignored. Suites accept `--binary PATH` as an alternative to `SCOUR_BIN` (via the runner's own `--binary`). They never need `sudo` and never apply changes against real paths.
