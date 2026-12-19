# Installing scour locally

This page covers building scour from source on a Mac and putting the `scour` CLI on your `PATH`. There is no public release download, Homebrew tap, or notarized/signed binary yet; those are intentionally out of scope for this slice.

## Requirements

- macOS 13 or later (Apple Silicon first; the Swift/C++ v1 engine is macOS-only).
- Xcode or the Swift 6 toolchain (`swift --version` should report Swift 6.x and macOS 13+ SDK). Xcode Command Line Tools alone are not enough if the Swift toolchain is older than 6.
- `git` on `PATH` for git-aware guards (`git-worktree`, `scratch-clone`). `scour doctor` checks this.
- No sudo is needed to build or install the CLI into your home directory. scour never invokes sudo at runtime either.

## Build the CLI

From the repository root:

```sh
swift build -c release --package-path implementations/swift-cpp
```

The release binary is at:

```sh
swift build -c release --package-path implementations/swift-cpp --show-bin-path
# .../implementations/swift-cpp/.build/release/scour
```

Run it straight from the build directory if you just want to try it:

```sh
"$(swift build -c release --package-path implementations/swift-cpp --show-bin-path)/scour" --version
```

## Install to `~/.local/bin` and add it to `PATH`

A per-user install needs no administrator privileges:

```sh
install -d "$HOME/.local/bin"
install -m 0755 \
  "$(swift build -c release --package-path implementations/swift-cpp --show-bin-path)/scour" \
  "$HOME/.local/bin/scour"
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

The SwiftUI menu bar app is a separate SwiftPM package that shells out to the engine; it does not need `scour` on `PATH` when bundled, because the helper is placed at `ScourMenuBar.app/Contents/Helpers/scour`.

```sh
apps/scour-menubar/build-app.sh   # release build, bundles the engine helper, ad-hoc signs
open apps/scour-menubar/.build/ScourMenuBar.app
```

The default bundle is ad-hoc signed for local use only. There is no Developer ID signing, notarization, or public release pipeline in this slice. For unbundled development (`swift run --package-path apps/scour-menubar`), point the app at a built engine in its Settings panel or have `scour` on `PATH`.

## Local verification and CI

CI runs on GitHub-hosted macOS runners via `.github/workflows/ci.yml`. It builds the release engine with `-Xswiftc -DSCOUR_TEST_SEAMS` (fixture-only process/simctl/tmutil overrides are compile-gated and absent from production builds), runs the black-box contract tests with `SCOUR_BIN` pointed at the built binary (all tests generate temporary fixtures under the runner's temp directory and never target real user paths), builds the menu bar app, and runs its unit tests. It uses no signing certificates, secrets, releases, or Homebrew publishing.

Run the same core checks locally from the repo root:

```sh
swift build -c release -Xswiftc -DSCOUR_TEST_SEAMS --package-path implementations/swift-cpp
SCOUR_BIN="$(swift build -c release -Xswiftc -DSCOUR_TEST_SEAMS --package-path implementations/swift-cpp --show-bin-path)/scour" \
  ./bench/contract-tests
swift build --package-path apps/scour-menubar
swift test --package-path apps/scour-menubar
```

Production releases (`build-app.sh`, a normal `swift build -c release`) omit `SCOUR_TEST_SEAMS`, so the fixture environment variables are ignored. Contract tests accept `--binary PATH` as an alternative to `SCOUR_BIN`. They never need `sudo` and never apply changes against real paths.
