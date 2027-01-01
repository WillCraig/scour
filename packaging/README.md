# packaging

Distribution extras for scour, generated from the real CLI surface
(`scour --help` and `scour optimize` with no arguments, cross-checked
against `docs/SPEC.md` — no flags are documented here that the binary
does not accept, and `--apply` is only ever offered for `clean` /
`optimize`).

| Path | What |
|---|---|
| `homebrew/scour.rb` | Homebrew formula (tap): builds scour from source with the Blood 0.0.30 compiler and installs the binary, completions, and man page. |
| `completions/scour.bash` | bash completion. |
| `completions/scour.zsh` | zsh completion. |
| `completions/scour.fish` | fish completion. |
| `man/scour.1` | Man page. |
| `scheduled/` | Report-only weekly scan via launchd (or cron): a wrapper script + plist template + install README. Never deletes; no engine daemon. |

## Status: v0.1.0 released

`homebrew/scour.rb` carries the real `sha256` for the v0.1.0 tag archive
and declares `license "MIT"`. The published tap formula lives in the
[`WillCraig/homebrew-tap`](https://github.com/WillCraig/homebrew-tap)
repository and installs via its fully-qualified name (the short name
`scour` collides with an unrelated homebrew-core SVG scrubber):

```sh
brew install WillCraig/tap/scour
```

Prebuilt arm64 binaries and `SHA256SUMS` are attached to the
[GitHub release](https://github.com/WillCraig/scour/releases/tag/v0.1.0).
To build from a checkout without Homebrew:

```sh
export PATH="$HOME/.blood/bin:$PATH"   # Blood 0.0.30 toolchain
(cd implementations/blood && blood build --release -o /tmp/scour .)
/tmp/scour doctor
```

Blood itself has no Homebrew formula, so source builds need the Blood
0.0.30 compiler (`blood` on PATH or at `~/.blood/bin/blood`) and
Apple Clang 17+ on PATH (Xcode 16.3+ / current Command Line Tools) — the
formula checks for both and fails with instructions if they are
missing. Signing/notarization is not set up yet (including for release
binaries).

## Installing completions and the man page by hand

Without Homebrew, copy the files into your usual locations, e.g.:

```sh
# bash (Homebrew's bash-completion dir on Apple Silicon shown; use
# `brew --prefix` if you have Homebrew, else your bash-completion dir)
cp packaging/completions/scour.bash "$(brew --prefix)/share/bash-completion/completions/scour"

# zsh (first line #compdef keeps direct sourcing working too)
cp packaging/completions/scour.zsh "$(brew --prefix)/share/zsh/site-functions/_scour"

# fish
cp packaging/completions/scour.fish ~/.config/fish/completions/scour.fish

# man page
cp packaging/man/scour.1 "$(brew --prefix)/share/man/man1/"
```
