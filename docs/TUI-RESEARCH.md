# TUI research (issue #78)

**Date:** 2026-12-28. **Question:** should scour grow a mole-like
terminal UI, and if so, on what — OpenTUI, or something else?

## Verdict

Build the TUI as a **separate Blood binary on `pkg/tui`**
(`apps/scour-tui-blood/`, binary `scour-tui`), subprocess-only against
`schema_version: 1`, exactly like the window app
(`apps/scour-menubar-blood/`). Do not adopt OpenTUI for scour.

OpenTUI is the stronger renderer in the abstract, but it is the wrong
trade for this repo: it adds a Bun/TypeScript/npm toolchain (or
Node 26.4+ with `--experimental-ffi`) to a pure-Blood project, its
compiled hello-world is **146 MB** against **878 KB** for the
equivalent `pkg/tui` program (both probed locally, appendix A), and
every model/parser the TUI needs already exists in Blood in the
window app. Blood's own TUI toolkit ships in the pinned 0.0.30
toolchain, has the widgets scour needs (virtualized lists, tables,
confirm dialogs, spinners, fuzzy filtering) plus a headless test
harness, and keeps the Homebrew formula, release artifacts, and
`blood check`/`blood test` gates single-stack.

Recommended first slices:

1. **S0 — skeleton + shared client lib.** Extract the window app's
   UI-free client code (models, engine client, categories,
   formatting, preview selection, stores) into a shared Blood
   package; stand up `scour-tui` with engine discovery/gate, main
   menu, terminal restore, and headless tests. Spike the one real
   unknown: streaming `--progress` polling inside the `tui.run`
   loop.
2. **S1 — scan/clean (the core value).** Options → streaming scan
   progress → virtualized item selection with unsafe rows locked →
   engine dry-run preview → confirm naming exact items and counted
   bytes → apply with live per-item events and Cancel → completion
   summary + audit. Trash-only in v1; `--permanent` stays CLI-only.
3. **S2 — analyze drill-down.** Re-run `analyze --json` per level;
   read-only, no deletion (unlike mole — see guardrails).
4. **S3 — status dashboard.** Poll `status --json`; no engine
   change needed initially.
5. **S4 — doctor + optimize.** Doctor checks with the window app's
   attention mapping; optimize task picker with dry-run → apply.

Entry point: ship `scour-tui` beside `scour` first. A bare `scour`
on a TTY launching the TUI (mole's behavior) is a later, small
launcher change plus a SPEC amendment — it must not be smuggled in
ahead of the contract, because today `scour` with no command prints
help and exits 0.

Open decisions for Will are collected at the end; none block S0.

## What "like mole" actually means

Mole 1.78.0 (inspected locally; `tw93/Mole`, GPL-3.0) is often
described as a TUI, but it is really three layers:

| Layer | Implementation | Covers |
|---|---|---|
| Bash inline menus | hand-rolled ANSI in `lib/core/ui.sh` + `lib/ui/*.sh` (cursor moves, `read_key`, paginated selectors, spinners; output on stderr, no alternate screen for menus) | main menu (`mo` with no args), clean, uninstall app picker, purge, installer, optimize, slim, history |
| Go alternate-screen TUIs | Bubble Tea v2 (`charm.land/bubbletea/v2` + Lip Gloss/Ultraviolet, per binary strings) — `cmd/analyze` → `analyze-go` (5.7 MB), `cmd/status` → `status-go` (5.8 MB) | `mo analyze` disk explorer (navigate, filter, move to Trash), `mo status` live dashboard |
| Machine surfaces | `analyze --json`, `status --json` / `--watch` NDJSON, `history --json`; `status` falls back to one JSON snapshot when stdout is not a TTY | scripting/agents |

Lessons worth taking, and one trap to avoid:

- **Bare invocation is the menu.** `mo` with no command opens a
  numbered/arrow-key menu; every flow is discoverable without
  memorizing subcommands. That, more than any animation, is the UX
  worth matching.
- **Previews before destruction.** Clean/uninstall/purge all have
  `--dry-run` equivalents and per-item selection. scour's engine
  contract already enforces this more strictly than mole does.
- **The split stack is a cost, not a model.** Mole's bash re-implements
  `charmbracelet/x/ansi` string-width tables by hand so shell and Go
  menus line up (`lib/core/ui.sh` spends hundreds of lines on
  Unicode width). scour should have one TUI language, one width
  implementation, one test story.
- **Terminal-escape injection is a real input class.** Mole sanitizes
  app-bundle display names before rendering them; scour renders
  paths, reasons, and owner-app names — all attacker-influenceable
  strings. Any framework choice must sanitize (Blood:
  `v.text_untrusted`, `terminal.sanitize`/`has_term_hazard`).
- **Mole's analyze deletes from the explorer** ("Move to Trash is
  available after the scan finishes"). scour's SPEC makes analyze
  strictly report-only (`--apply` is a usage error). Do not copy
  delete-from-analyze without a separate SPEC decision.

Mole is GPL-3.0 and scour is MIT: study behavior, never copy code
or text.

## What scour already has (the TUI is a client, not an engine)

The engine needs **no changes for S1–S4**. Existing contracts
(`docs/SPEC.md`) cover a full TUI:

- `scan`/`clean --json` — items with `safe`, `reason`, `scope`,
  `contained_by`, `prune_only`, `report_only`, `selected`,
  `disposition`/`trash_path`; summaries split reclaimable vs
  skipped vs freed vs trashed.
- `--progress` — NDJSON on stderr: `progress` (phase, items scanned,
  bytes found, coarse `current_path`, `percent` or honest `null`),
  `error`, deletion events (`item_delete_started`, `item_deleted`,
  `item_trashed`, `item_delete_failed`, `item_skipped_unsafe`), and
  terminal `done`/`clean_completed` whose totals must equal the
  JSON summary. This is a ready-made live-UI and audit stream.
- `--selection-file` / `--path` — the only sanctioned deletion
  route for a UI: preview with the same selection, then
  `clean --apply --selection-file`; the engine re-discovers and
  re-checks everything at deletion time, so a stale or hostile
  selection cannot widen what is deletable.
- `analyze --json` (bounded largest-paths tree), `status --json`
  (volumes/memory/load/battery/thermal/top pressure sources,
  <1 s target), `doctor --json`, `optimize <task> --json`
  (5 tasks, dry-run by default, `manual_command` for privileged
  work) — one screen each, no new engine work.
- Exit codes 0/1/2 and byte-identical non-`--progress` behavior to
  preserve.

The window app is the reference client: subprocess-only, no verdict
or deletion logic, streaming runs via `std.sys.spawn_io` polled
from UI ticks, Cancel = process-group abort of the engine only,
audit JSONL assembled solely from engine-confirmed events. The TUI
should reuse, not re-decide, all of that. Concretely reusable Blood
today (line counts 2026-12-28): `models.blood` (403, schema-1
parsers incl. progress events), `engineclient.blood` (432,
discovery/gate/streaming/cancel), `categories.blood` (246),
`formatting.blood` (72), `preview.blood` (115, pure selection
state), `stores.blood` (325, selection files/audit/last-scan) —
about 1,600 lines a non-Blood TUI would have to rewrite and keep in
sync forever.

## Candidates evaluated

Versions checked 2026-12-28. "Hello size" is a minimal program
built locally where noted (appendix A); framework rows without a
probe cite the installed mole binaries or registry metadata.

| Candidate | Hello / ship size | Runtime needed | Verdict |
|---|---:|---|---|
| **Blood `pkg/tui`** (+ `pkg/terminal`) | **878 KB** single Mach-O, `libSystem` only (probed) | none | **Pick** |
| OpenTUI (`@opentui/core` 0.9.19, TS/React/Solid) | **146 MB** `bun build --compile` (probed); else Bun ≥1.3.14 at runtime + 18 MB core + 7 MB native pkg (6.6 MB `libopentui.dylib`) | Bun, or Node ≥26.4 + `--experimental-ffi` | Reject for scour |
| OpenTUI Rust bindings | links same 6.6 MB native lib + Rust binary | none (but Rust toolchain to build) | Reject (foreign stack, no gain over `pkg/tui`) |
| Bubble Tea v2 (Go, v2.4.1) + Lip Gloss/Bubbles | 5.7–5.8 MB (mole's two binaries) | none | Runner-up if `pkg/tui` didn't exist |
| Ratatui 0.30.2 (Rust) | single Rust binary, MBs | none | Reject (foreign stack) |
| Ink 8 (React/Node) | needs Node at runtime | Node | Reject (runtime dep, renderer weaker than OpenTUI) |
| Bash/inline prompts (`fzf`/`gum`-style) | tiny | shell (+ external picker) | Reject (can't do streaming progress, cancel, counted-byte confirm safely) |
| Hand-rolled on `pkg/terminal` | tiny | none | Reject (rebuilds `pkg/tui`: layout, focus, VList, sanitize) |

### Blood `pkg/tui` — why it wins here

- **Already in the pinned toolchain.** Verified on tag `v0.0.24`, still present in `v0.0.30`:
  `pkg/tui` + `pkg/tui/kit` (`chrome`, `dialog`, `feedback`,
  `table`) with `caps: [.Env]`, zero C sources, no `pkg/ui`/GPU
  dependency. Whole-cell retained-frame rendering over
  `pkg/terminal`, sharing `ui.tokens` with the window app.
- **Widgets match scour's screens:** `VList` (Fenwick-tree
  virtualized variable-height list with tail-follow), `tui.kit`
  table (columns/sort/state), confirm `modal`/`confirm_dialog`,
  `status_bar`/`key_hints`/`tabs`/`panel`/`card`, spinner/toast,
  progress leaf, text inputs, overlays with focus traps, mouse +
  keyboard, fuzzy command filtering (`commands.blood` + `fuzzy`
  package). Select/multiselect/tree are compositions, not kit
  widgets — that is S0/S1 work, on solid primitives.
- **Headless tests exist:** `tui.TestApp` renders to memory
  (`draw`, `press`, `contains`) with layout/focus audits, so
  `blood test` in CI (macos-15, no TTY) can gate screens — the
  probe's TestApp test passed locally.
- **Safety affordances are first-party:** `v.text_untrusted` for
  external strings, `terminal.has_term_hazard`/`sanitize`, width
  via `ui.tokens` honoring terminal caps. Same org maintains the
  compiler scour already depends on; upgrade risk is the *same*
  risk already tracked in issue #59, not a second one.
- **Size/startup fit scour's brand.** scour sells speed and a
  1.5 MB engine; an 878 KB TUI client keeps `brew install` and
  release `SHA256SUMS` story unchanged. Build was `blood pkg lock`
  (6 deps) + `blood build --release` in 9.8 s for the probe.

Honest weaknesses: Blood is pre-1.0 (0.0.30), so `pkg/tui` APIs can
break on toolchain upgrades; the kit is deliberately small (no
ready-made select/tree/date widgets); there is no large third-party
component ecosystem to copy from; and nobody has shipped a
scour-scale app on it that we can imitate. Mitigation is the S0
spike plus keeping view code thin over tested pure state (the
window app's `viewmodel.blood` pattern).

### OpenTUI — excellent, and still the wrong pick

OpenTUI (`anomalyco/opentui`, MIT, 0.9.19, ~14.3k stars) is a Zig
native core with a C API, driven from TypeScript (`@opentui/core`
imperative renderables) or React/Solid reconcilers, flexbox (Yoga)
layout, Select/Input/Textarea/ScrollBox/TextTable, keymap package,
clipboard/notifications, even images/video/3D. OpenCode runs it in
production at scale after migrating off Go/Bubble Tea — that
pedigree is real, and if scour were a TypeScript product this
research would recommend it without a contest.

For scour the costs dominate:

- **Distribution.** `bun build --compile` of a one-text hello
  produced a **146 MB** executable (Bun runtime baked in). The
  alternatives are requiring Bun ≥1.3.14 on the user's machine
  (scour currently needs no runtime at all), or Node ≥26.4 with
  ESM + `--experimental-ffi` (this dev Mac has Node 22). Homebrew
  formula, release binaries, signing, and CI all gain a second
  toolchain (Bun + Zig-built native artifacts via npm optional
  deps: `@opentui/core` 18 MB + `@opentui/core-darwin-arm64`
  7 MB including the 6.6 MB dylib; probe `node_modules` was
  78 MB).
- **Duplication.** Schema-1 parsing, progress/audit accounting,
  selection-file writing, categories, and formatting would be
  rewritten in TS and drift against the Blood originals — the
  exact failure mode visible in mole's bash/Go width tables.
- **Churn.** 0.9.x, weekly releases, pre-1.0 API surface. scour
  would pay that churn *in addition to* Blood's.
- **Overkill.** scour needs tables, lists, dialogs, progress —
  not flexbox media, embedded terminals, or Three.js.

The exotic middle path — bind OpenTUI's C API (`opentui.h`) from
Blood FFI — was considered and rejected: it discards a maintained
first-party Blood toolkit for hand bindings to a fast-moving C
ABI, and still ships the 6.6 MB dylib.

### Bubble Tea (mole's stack) and the rest

Bubble Tea v2 + Lip Gloss is proven (mole's two 5.7–5.8 MB
binaries, countless CLIs), its Elm-style Model/Update/View maps
well onto scour's run-state machine, and Go is installed locally.
It loses only on repo fit: a second language/toolchain in the
formula and CI, and Go rewrites of the Blood client code. If
`pkg/tui` were missing or the S0 spike fails, Bubble Tea is the
fallback recommendation. Ratatui (mature, immediate-mode) has the
same foreign-stack problem with more DIY widget work; Ink keeps a
Node runtime dependency; Python/Textual-style packaging is the
worst fit for a single-binary macOS tool. None were probed —
probing three foreign stacks to confirm "they render text" would
not change the deciding criteria (toolchain, reuse, ship size).

## Proposed design

### Shape: third client, same contract

```
implementations/blood/        engine (unchanged for S1–S4)
apps/scour-client-blood/      NEW shared lib: models, engine
                              client, categories, formatting,
                              preview, stores (no ui, no tui)
apps/scour-menubar-blood/     window app, re-pointed at the lib
apps/scour-tui-blood/         NEW: pkg/tui views + state only
        │
        └─ subprocess ──▶ scour scan/clean --json --progress
                        scour clean --apply --selection-file …
                        scour doctor/status/analyze/optimize --json
```

- The shared lib is extracted by `.Path` dependency, not copied —
  one parser/audit implementation for both UIs. Extracting it is
  S0's main refactor; the window app's tests gate it.
- `scour-tui` discovers the engine like the window app does
  (override → sibling binary next to `scour-tui` → `PATH` dirs),
  then gates on `--version` shape + `--help` capability probe +
  `doctor --json` schema check. Missing/incompatible engine is a
  rendered error screen with the install path, never a stack
  trace or a half-enabled UI.
- Alternate screen for the app (like mole's Go TUIs), with a
  plain-text summary printed after exit when a clean ran, so the
  shell scrollback keeps a record. Non-TTY stdin/stdout exits 2
  with one clear line on stderr — never ANSI into a pipe. Honor
  `NO_COLOR`, terminal caps (`terminal.caps_from_env`), resize,
  and a minimum-size notice instead of a broken layout below
  roughly 80×24.

### Screens and flows

| Screen | Engine calls | Notes |
|---|---|---|
| Menu / home | `doctor --json`, `status --json` (header: disk free) | Scan & clean, Analyze, Status, Doctor, Optimize, Quit; attention badge from doctor (empty protected list, Full Disk Access) |
| Scan options | — (flags only) | include-global toggle, opt-in categories, older-than/fresh-build days, roots shown read-only from config in v1 |
| Scanning | `scan --json --progress` | phase, spinner, items/bytes counters, honest indeterminate state when `percent: null`, coarse current path, Cancel |
| Results & select | final JSON in memory | virtualized table grouped by category, sort by size/age/path, `/` fuzzy filter (paths), detail pane with full path + `reason` + containment; unsafe/report-only/prune-only rows visible but locked |
| Preview | `clean --json --progress --selection-file` (dry run) | engine re-verdicts render refusals per item; counted (non-contained) bytes only in totals |
| Confirm | — | modal naming item count + counted bytes + disposition (Trash, recoverable); explicit confirm key, Esc always backs out |
| Cleaning | `clean --apply --json --progress --selection-file` | per-item deleting/trashed/deleted/failed/skipped feed, freed-vs-trashed counters kept separate, Cancel aborts engine subtree only |
| Done | audit append | summary from engine terminal event + final JSON; partial-failure state is first-class, cancelled cleans write a partial audit from confirmed events only |
| Analyze | `analyze --json --top/--depth <path>` per level | bars + sizes, Enter drill / Backspace up, re-run per directory; no delete, no Trash |
| Status | `status --json` polled (~2 s) | volumes, memory pressure, load, battery, thermal, top pressure sources; Enter on a pressure source jumps to a pre-filtered scan |
| Doctor | `doctor --json` | checks list, attention items first, detail text verbatim |
| Optimize | `optimize <task> --json` → `--apply` | 5 fixed tasks with risk text; report-only tasks show `manual_command`, never run it |

Keys (shown in a persistent `key_hints` bar): arrows/`j`/`k`
move, `space` toggle, `a`/`n` all/none safe, `/` filter, `s`
cycle sort, `enter` advance/drill, `esc` back, `ctrl-c` cancel
run or quit at menu, `q` quit at menu. Mouse: click/hover/scroll
where `pkg/tui` supports it; keyboard remains complete without it.

### Safety guardrails (non-negotiable, inherited)

1. **No deletion or verdict code in the TUI** — grep-verifiable,
   same standard as the window app. The only mutating call is
   `clean --apply --selection-file` (plus `optimize --apply` for
   its fixed cache targets) after preview + confirm.
2. Unsafe items are locked, never hidden and never selectable;
   category toggles expand to currently-`safe` items only (engine
   semantics, re-checked by the engine regardless).
3. Confirm totals use counted bytes (containment rule), and every
   surface keeps freed vs trashed distinct — "trashed (recoverable;
   not freed until Trash is emptied)", never "freed" for a trash.
4. v1 is **Trash-only**: no `--permanent` affordance in the TUI
   (CLI keeps it). Revisit only with an explicit danger design.
5. Cancel/quit mid-apply aborts only the engine process group;
   the audit records confirmed events only, never UI guesses.
6. All engine/user strings render via untrusted-text paths
   (paths, reasons, app names can contain terminal escapes).
7. Engine re-checks at deletion time are surfaced, not masked:
   `item_skipped_unsafe` after a flip is a visible outcome.
   `optimize` privileged work stays copy-paste `manual_command`;
   the TUI never runs sudo, never prompts for a password.
8. `clean --clear-simulators` stays CLI-only in v1 (it cannot be
   combined with `--progress`/selections by SPEC); a TUI flow, if
   ever, is its own danger-screen slice.

### Packaging, CI, docs

- Homebrew formula gains a second `blood build` + `bin.install
  "scour-tui"`; prebuilt release adds one arm64 binary to
  `SHA256SUMS`; manual install docs list both. No new build deps.
- CI adds `(cd apps/scour-tui-blood && blood check && blood test
  && blood lint)` beside the window-app job; TestApp tests need
  no TTY. A PTY smoke test (scripted keystrokes against fixture
  engine output) belongs in `bench/` once S1 lands.
- SPEC needs an informational TUI section mirroring the menu-bar
  section (consumer of the contract, attention mapping, audit
  location) — written with S1, not pre-invented here. Man page
  and completions gain `scour-tui` entries when it ships.

### Risks and the S0 spike

| Risk | Spike / mitigation |
|---|---|
| Streaming subprocess inside `tui.run`: `IoChild` is linear and cannot live in draw state; polling must wake the render loop without busy-waiting | S0 must prove `spawn_io` + `WakeChannel`/channel inbox (or custom `poll_host` loop) streaming real `scan --progress` events into a progress screen with working Cancel. This is the go/no-go gate; window app's closure-slot pattern (#47) is the starting point |
| Thousands of items in the select table | `VList` + kit table integration is DIY; test with a synthetic 10k-item scan document in TestApp |
| `pkg/tui` API breakage on Blood upgrades (#59) | thin views over pure state; pin stays with the repo toolchain pin; upgrade cost already paid by engine+window app |
| Terminal matrix (Terminal.app, Ghostty, iTerm2, WezTerm, tmux, ssh) | caps-driven rendering + manual matrix pass before release; keep a low-color legible theme |
| Audit location collision with window app | decide before S1 (open decision 3); default proposal: TUI writes its own app-support dir, readers tolerate both |
| Disk-full edge: TUI launched *because* disk is at 97% | TUI must not write caches; selection/audit files are small and their write failures surface inline (window app already does this) |

Rough sizing (relative, not a schedule): the window app is
~3,300 lines including ~1,600 reusable client lines. Expect S0
(extraction + skeleton + spike) to be the fiddliest slice, S1
comparable to the window app's view/viewmodel (~1,400 lines),
S2–S4 each a few hundred lines plus tests.

### Later, explicitly out of the first slices

- Bare `scour` on a TTY launching `scour-tui` (engine-side
  `exec` launcher + SPEC/help amendment; piped behavior
  unchanged).
- History/audit viewer screen (mole `history` parity) over the
  audit JSONL, once the location decision settles.
- `status --watch` NDJSON in the engine (mole parity) if polling
  proves too coarse; `analyze --progress` if large-tree waits
  need liveness. Both are engine slices with their own contract
  tests, not prerequisites.
- Clear-simulators flow, config editing (protected paths are
  safety-critical; display-first, edit only with a design),
  themes beyond dark/light-from-caps.

## Open decisions

1. **Entry name:** `scour-tui` binary (recommended) vs delaying
   until a `scour tui`/bare-TTY launcher exists.
2. **First-scope:** S1 scan/clean only (recommended), or include
   analyze/status in the first shipped cut?
3. **Audit home:** TUI-local dir vs shared with the window app
   (`~/Library/Application Support/ScourMenuBar/audit.jsonl`).
4. **Permanent delete in TUI:** recommended *no* for v1; confirm
   that Trash-only is acceptable.
5. **Mouse required?** Recommended keyboard-complete, mouse as
   enhancement. Confirm no mouse-only flows.

## Appendix A — probes run 2026-12-28 (this Mac, artifacts deleted)

Machine: Apple Silicon, macOS 27.3.1, 12–13 GiB free (probes run
sequentially in `$TMPDIR`, ~373 MB peak, removed after).

**Blood `pkg/tui` counter** (the `pkg/tui` README program,
namespace adapted; manifest per its instructions:
`Dep { name: "tui", source: .Blood, caps: [.Env], allow_ffi: true }`
+ `Grant { via: ["tui", "terminal"], … }` + `ffi: Ffi {}`):

```
$ blood pkg lock    # pkg: 6 verified dependencies
$ blood check       # ok: check
$ blood test        # ok listed=0 picked=1 executed=1 passed=1 (TestApp: Enter → "Count: 1")
$ time blood build --release -o ./tui-probe-bin   # 9.8 s
-rwxr-xr-x  878K  tui-probe-bin   (Mach-O arm64; otool -L: libSystem only)
# PTY drive: alternate screen + mouse/paste enables, "Count: 0" rendered, q → exit 0
```

(Note: the PTY delta after Enter didn't contain the literal
`Count: 1` — retained-frame diffing repaints changed cells only;
the increment itself is proven by the TestApp test above.)

**OpenTUI hello** (`@opentui/core@0.9.19`, one `TextRenderable`,
`q` quits; local Bun 1.5.0):

```
$ bun add @opentui/core@0.9.19   # node_modules 78 MB (@opentui/core 18 MB,
                                 # core-darwin-arm64 7 MB incl. 6.6 MB libopentui.dylib)
$ bun run index.ts               # PTY: "Hello" rendered, q → exit 0
$ bun build --compile --outfile ./opentui-bin ./index.ts
-rwxr-xr-x  146M  opentui-bin    # standalone copy (no node_modules) renders "Hello"
```

The compiled copy rendered standalone but didn't exit on the
probe's `q` (killed after timeout); the `bun run` copy exited
cleanly. Recorded as observed probe behavior, not counted
against the framework — the deciding numbers are size, runtime,
and code duplication.

**Reference sizes (installed):** scour engine 1.5 MB
(`~/.local/bin/scour`); mole 1.78.0 total 14 MB in the Cellar,
`analyze-go` 5.7 MB + `status-go` 5.8 MB of it.

## Appendix B — sources

- scour: `docs/SPEC.md` (commands, JSON, progress stream,
  selection, invariants), `docs/ARCHITECTURE.md` (D1–D5 client
  decisions), `apps/scour-menubar-blood/` (reference client),
  `docs/MOLE-PARITY.md`.
- Mole 1.78.0: installed tree under
  `/opt/homebrew/Cellar/mole/1.78.0/` (`bin/mo`,
  `libexec/bin/{analyze-go,status-go,*.sh}`,
  `libexec/lib/{core/ui.sh,ui/*.sh}`), `mo --help`,
  `analyze-go/status-go --help`, binary strings (`tw93/mole`
  cmd paths, `charm.land/bubbletea/v2`), GitHub `tw93/Mole`
  (GPL-3.0) `cmd/{analyze,status}` layout.
- Blood 0.0.30: `blood guide ui`, `blood guide packages`,
  `pkg/tui/README.md` + `INTERFACE.md` and `pkg/tui/kit/` file
  list on tags `v0.0.24`–`v0.0.30` (`anomalyco/blood`, default branch `dev`).
- OpenTUI 0.9.19: `anomalyco/opentui` README + repo metadata,
  `opentui.com/docs` (runtime support: Bun ≥1.3.14 / Node
  ≥26.4 + `--experimental-ffi`; component catalog),
  `packages/core/package.json`, npm registry metadata,
  installed-package README from the probe.
- Framework versions: Bubble Tea `v2.4.1`, Ratatui `0.30.2`,
  Ink `8.0.0` (GitHub releases / npm, 2026-12-28).
