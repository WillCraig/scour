# scour-tui (S1: scan, select, preview, Trash)

Terminal UI for scour, built on Blood `pkg/tui` per
[docs/TUI-RESEARCH.md](../../docs/TUI-RESEARCH.md) (issue #78 / #82).
S1 adds the scan/clean flow on top of the S0 streaming spike. The
binary stays subprocess-only against `schema_version: 1`: no verdict
or deletion logic lives here. The only mutating call is
`scour clean --apply --selection-file` after an engine dry-run
preview and a confirm dialog. Removal is Trash-only; `--permanent`
stays CLI-only.

## Build and run

Requires the repo-pinned Blood 0.0.30 toolchain (as in CI:
`blood toolchain install 0.0.30 && blood toolchain default 0.0.30`).

```sh
apps/scour-tui-blood/build.sh        # writes .build/scour-tui
apps/scour-tui-blood/.build/scour-tui [root]
```

The optional `root` is passed to the engine; with no root the engine
defaults apply.

Engine discovery: `$SCOUR_ENGINE` → a `scour` binary next to
`scour-tui` → `PATH`. The engine is gated on `--version` shape,
`--help` capabilities (`--progress`/`--selection-file`), and
`doctor --json` schema before the menu enables; a missing or
incompatible engine renders an error screen, never a stack trace.

## What S1 includes / excludes

Includes: main menu, streaming scan with a progress bar (honest
unknown percent when the engine reports `null`), grouped results
with locked unsafe rows, selection of currently-safe items, engine
dry-run preview via `--selection-file`, confirm naming item count
and counted bytes, Trash apply with live per-item events, Cancel,
and a completion summary that keeps trashed vs freed distinct.

Excludes (later slices): scan options screen, analyze (S2), status
(S3), doctor/optimize screens (S4 — those menu entries remain
placeholders). Keyboard is complete. Shared-client extraction from
the window app is still the follow-up.

## Keys

| Key | Menu | Scanning / preview / clean | Results | Confirm | Done / placeholder / error |
|---|---|---|---|---|---|
| `j`/`k`, ↑/↓ | move | — | move | — | — |
| `Space` | — | — | toggle safe row | — | — |
| `a` / `n` | — | — | all / none safe | — | — |
| `Enter` | select | — | preview | move to Trash | — |
| `Ctrl-C` | quit (toolkit) | cancel run | quit (toolkit) | — | quit (toolkit) |
| `Esc` | — | cancel run | back to menu | back to results | back to menu |
| `q` | quit | — | quit | — | quit |

## Gates

```sh
(cd apps/scour-tui-blood && blood check && blood test && blood lint)
```
