# scour-tui (S0: spike + skeleton)

Terminal UI for scour, built on Blood `pkg/tui` per
[docs/TUI-RESEARCH.md](../../docs/TUI-RESEARCH.md) (issue #78).
S0 (issue #82) proves the one real unknown — streaming
`scour scan --json --progress` NDJSON inside the `tui.run` loop with
working Cancel — and stands up the skeleton. It is subprocess-only
against `schema_version: 1` like the window app: no verdict or
deletion logic lives here, and S0 issues read-only calls only.

## Build and run

Requires the repo-pinned Blood 0.0.30 toolchain (as in CI:
`blood toolchain install 0.0.30 && blood toolchain default 0.0.30`).

```sh
apps/scour-tui-blood/build.sh        # writes .build/scour-tui
apps/scour-tui-blood/.build/scour-tui [root]
```

The optional `root` is passed to `scour scan --root`; with no root
the engine defaults apply (config roots, else `~/Developer`).

Engine discovery: `$SCOUR_ENGINE` → a `scour` binary next to
`scour-tui` → `PATH`. The engine is gated on `--version` shape,
`--help` capabilities (`--progress`/`--selection-file`), and
`doctor --json` schema before the menu enables; a missing or
incompatible engine renders an error screen, never a stack trace.

## What S0 includes / excludes

Includes: main menu (Scan & clean / Analyze / Status / Doctor /
Optimize / Quit), the streaming scan progress screen (phase,
items/bytes counters, honest unknown percent, coarse current path,
Cancel), alternate-screen restore on exit, `NO_COLOR`/terminal caps
via `caps_from_env`, `key_hints` footer, and the non-TTY guard
(piped stdin/stdout exits 2 with one stderr line, no ANSI).

Excludes (later slices): scan options and item selection/clean
(S1), analyze (S2), status (S3), doctor/optimize screens (S4 —
menu entries are placeholders in S0). Mouse menu navigation is an
S1 enhancement; keyboard is complete. The window app's client code
is copied in adapted form for S0; extracting
`apps/scour-client-blood` as a shared package is the follow-up.

## Keys

| Key | Menu | Scanning | Done / placeholder / error |
|---|---|---|---|
| `j`/`k`, ↑/↓ | move | — | — |
| `Enter` | select | — | — |
| `Ctrl-C` | quit (toolkit) | cancel scan | quit (toolkit) |
| `Esc` | — | cancel scan | back to menu |
| `q` | quit | — | quit |

## Gates

```sh
(cd apps/scour-tui-blood && blood check && blood test && blood lint)
```
