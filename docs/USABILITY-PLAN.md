# Scour usability plan: one word, like Mole

Issue: #88. Status: implemented on branch `usability/one-command-plan`.

## The target experience

A person types one word:

```
$ scour

Scour — find and clean junk on this Mac

Scanning… done in 3s

Safe to clean                                   6.8 GB
  Xcode build files (DerivedData)      12 items  3.1 GB
  Swift and Rust build folders         18 items  2.2 GB
  Homebrew, npm and pip download caches  3 items  560 MB
  App caches and logs (older than 14 days)        910 MB
  Browser caches                        6 items  120 MB
  Old installers in Downloads           2 items   40 MB

Kept, because it may hold your work              2.6 GB
  Projects with unsaved or unpushed changes  9    1.9 GB
  Build folders used in the last day        6    640 MB
  Protected folders                         4    110 MB
  scour deep --help shows the details

3 folders couldn't be read (macOS privacy). Run `scour doctor` to fix.

Move 6.8 GB to the Trash? [Y/n]
```

After yes:

```
✓ Moved 6.8 GB to the Trash.
  Space is freed when you empty the Trash.
  Changed your mind? Put items back from the Trash, or run `scour undo`.
```

Rules for this flow:

- **No arguments needed.** Plain `scour` scans and offers to clean. It never prints the help wall.
- **No config needed.** Sensible built-in defaults: scan the usual project folders (`~/Developer`, `~/Projects`, `~/code`, `~/src`, whichever exist) **and** the known global caches, including the generic per-app caches and logs that today need `--category … --include-global-caches`. A config file can still narrow or protect, but nobody has to write one.
- **Built-in protected paths** even with no config: `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.kube`, `~/.config`, `~/Documents`, `~/Desktop` (except installer files), `~/Pictures`, `~/Movies`, `~/Music`, iCloud Drive, Mail, Messages, Photos libraries, Keychains. Documents are never candidates.
- **One confirmation**, default yes on Enter. Answering `n` exits cleanly and changes nothing.
- **Trash by default.** Permanent deletion only with an explicit `--permanent`, which asks a second, typed confirmation.
- **Say what happened and how to undo.**

## Verbs

| Command | What it does |
|---|---|
| `scour` | Scan, show the summary, ask Y/n, move to Trash, summarize. |
| `scour --dry-run` (alias `scour scan`) | Same summary, never asks, never changes anything. |
| `scour --yes` | Same as `scour` without the question (scripts, agents). Still Trash. |
| `scour undo` | Lists what the last run moved to the Trash and restores it where the Trash still holds it; otherwise explains how to restore from the Trash in Finder. |
| `scour deep` | The extra, riskier buckets (simulators, device support, old worktrees and scratch clones, Docker/Colima data shown as review-only), each explained, still Trash or tool-native removal, still confirmed. |
| `scour doctor`, `scour analyze`, `scour status` | Stay, with friendlier labels. |

Old flags:

- **Keep working, hide from default help:** `--apply` (alias of `--yes` on `clean`), `--include-global-caches`, `--category`, `--older-than`, `--fresh-build-days`, `--root`, `--selection-file`, `--path`, `--progress`, `--config`, `--clear-simulators`. `scour clean --apply` keeps its current meaning so existing scripts and the GUI keep working.
- **Keep, clearly opt-in:** `--permanent`. If given without `--apply`/`--yes`, say so instead of silently printing a dry run.
- **Show in `scour --help`:** only the table above plus `--json`, `--verbose`, `--permanent`. `scour help --all` shows everything.
- `scour clean` stays as an alias of `scour` for compatibility.

## Output design

- **Summary first**, grouped by plain-English category ("Xcode build files", not `derived-data`). Internal ids stay in `--json` only.
- Two groups only: **Safe to clean** and **Kept, because it may hold your work**, with a count and size per category. Per-path detail only with `--verbose`.
- Sizes aligned in a column, decimal-friendly units are fine, fix `1 files`.
- Reasons in plain words and never repeat the path: "has unsaved changes", "used today", "protected".
- Unreadable paths become one line ("3 folders couldn't be read (macOS privacy). Run `scour doctor` to fix."), not bare `error:` lines.
- **Color** on a TTY, off when `NO_COLOR` is set, when stdout is not a TTY, or with `--json`.
- **Progress** on a TTY automatically for scans longer than about a second ("Scanning… ~/Library/Caches"), cleared when done. `--progress` NDJSON stays for machines.
- **Errors say what to do next.** `scour: unknown category 'bogus'. Valid categories: … (or run `scour --help`)`. `scour ~/Developer` is treated as a root, not "unknown command".
- Doctor uses friendly labels and wrapped lines (#81).

## Non-interactive and agent mode

- Detect a non-TTY stdout or stdin. Then **never prompt**: plain `scour` behaves as a dry run, prints the summary, and ends with "Nothing was changed. Run `scour --yes` to move these to the Trash."
- `--yes` in non-interactive mode cleans to Trash. `--permanent` non-interactively also requires `--yes`.
- `--json` keeps schema_version 1 and adds fields rather than renaming: `safe_bytes`, `kept_bytes`, `categories[]` with `label`, `action` (`preview`/`trashed`/`deleted`/`declined`), `undo_hint`. JSON never prompts.
- **Exit codes:** 0 success (including "nothing to clean" and a declined confirmation), 1 completed with skipped/unreadable paths (partial), 2 usage error, 3 refused for safety (e.g. `--permanent` without `--yes` when non-interactive). Unreadable TCC paths alone must not look like a crash; document 1 clearly.
- Add an **agent section to AGENTS.md** (and `scour help agents`): recommended calls `scour --json` (preview), `scour --yes --json` (clean to Trash), exit codes, and "never pass --permanent unless the user asked".

## Safety

- Trash by default; `--permanent` is the only path to hard deletion and is never implied.
- Never touch user documents or the built-in protected list; existing config protections still apply.
- Keep every existing guard: dirty/unpushed/stashed git state, tracked files, symlinks, mounts, running apps, fresh builds, unknown age fails closed, no sudo, simulator/worktree tool-native removal.
- Worktrees and scratch clones are **not** in the default one-word clean; they live under `scour deep`.
- Default categories must be regenerable caches and build output only.

## Tests

- **Output snapshot tests** for: `scour --dry-run` on a fixture HOME, the post-clean summary, non-TTY plain `scour`, `--help`, each error message, `--json` preview. Normalize sizes, paths, and ages. Respect `NO_COLOR`.
- **Sandbox fixtures:** every test runs with `HOME` pointed at a temp fixture (fake DerivedData, `.build`, `node_modules`, Homebrew cache, Library caches, a dirty git repo, a protected folder). Apply tests only ever run inside the fixture; Trash goes to the fixture Trash or a stub.
- Contract tests that existing `scan`/`clean --apply`/`--json` behavior is unchanged for current callers.
- Capture before/after terminal output of plain `scour` in the sandbox for the PR.

## Order of work

1. Defaults and scope for the no-argument run, plus built-in protected paths.
2. New grouped human renderer and summary (closes most of #81).
3. Confirmation, Trash flow, final summary, `undo`.
4. Non-TTY/`--yes`/`--json` additions/exit codes, agent docs.
5. `deep`, help cleanup, snapshots.
