# mo ↔ scour dry-run parity harness

> **Retired 2026-12-22 during the Blood conversion.** The harness code
> (`mo_parity.py`, its fixture tests, and synthetic samples) was removed
> when the repo became entirely Blood/Swift-free; the recorded Phase 2
> scorecard in [REPORT.md](REPORT.md) is preserved below as the historical
> result. The collector was a one-off research tool (not shipped, not in
> CI): it ran `mo clean/purge/installer --dry-run` back-to-back with
> `scour clean --json` and rendered the redacted comparison. To re-run a
> future comparison, restore the harness from git history
> (`git log -- bench/mo-parity`) and re-port, or recreate it against the
> Blood engine's unchanged `schema_version: 1` JSON.


Will's head-to-head test: run **Mole (`mo`) dry-runs first**, then **scour
dry-run immediately after** on the same machine state, parse both outputs, and
produce a redacted markdown scorecard explaining every difference.

**Nothing here ever deletes, moves, trashes, or applies anything.** The
collector only constructs `mo clean --dry-run`, `mo purge --dry-run`,
`mo installer --dry-run`, and `scour clean --json` (without `--apply`).
`assert_safe_argv()` rejects any forbidden/mutating flag and there is no
generic shell-exec mode.

## Phase 1 recon (recorded 2026-12-17)

- `mo` is installed at `/opt/homebrew/bin/mo` (Homebrew Cellar
  `mole/1.76.0`), `mo --version` → `Mole version 1.76.0`.
- Confirmed dry-run flags from `--help` (never invoked without them):
  - `mo clean --dry-run` (`-n`; `--whitelist` / `--external` are **not** used)
  - `mo purge --dry-run` (`--yes` is **never** passed; `--paths` is interactive)
  - `mo installer --dry-run`
  - `mo optimize --dry-run`, `mo slim --dry-run` exist but are not disk-junk
    comparison categories for this run.
- `mo clean`/`purge --dry-run` write a preview list to
  `~/.config/mole/clean-list.txt` even in dry-run. The collector backs up any
  existing copy both in memory and as `mo-clean-list.original.txt` (0600) in
  the untracked raw dir, copies the preview into the raw dir, and restores the
  original in a `finally` block. `SIGINT`/`SIGTERM`/`SIGHUP` are converted to
  an exception so that restore runs and the child process group is killed.
  Residual risk: `SIGKILL` or power loss during the mo run cannot run cleanup
  and may leave the preview list overwritten; the on-disk original copy in the
  raw dir is the manual-restore source. This is documented in `meta.json`.
- No `mo uninstall`, `optimize`, `remove`, `touchid`, `update`, or `--yes`.
  Uninstaller is excluded by design.

## Safety and privacy

- stdin is `/dev/null`; every child has a hard timeout (process group killed
  on expiry).
- **Preflight calls too** (`mo --version`/`--help`/`<sub> --help`,
  `scour --version`, and the mo purge help fallback) run with the same
  sandboxed env: `NO_COLOR=1`, `TERM=dumb`, `MOLE_TEST_NO_AUTH=1`, PATH shim
  blocking `sudo`/`osascript`, and stdin `/dev/null`. Blocked calls are
  recorded in `meta.json`.
- `assert_safe_argv()` is a fail-closed allowlist: executable basename must be
  `mo` or `scour`, subcommand must match, mo accepts only literal `--dry-run`,
  scour accepts only `--json`, `--include-global-caches`, `--category`, and
  `--root` (both `--flag value` and `--flag=value` forms parsed by flag name);
  unknown flags, short forms, `--apply=x`-style tokens, and positional args
  are refused. `collect --categories` also rejects unknown ids.
- Raw output, `meta.json` (contains personal paths), mo's preview list, and the
  optional `local-details.md` stay in an **untracked** directory (default
  `bench/results/...`, already gitignored). Never commit the raw dir.
- `report` emits a **redacted** scorecard by default: aggregate counts/bytes,
  category rows, reason classes, versions, load/disk, merged PR set — no item
  paths, project names, filenames, or usernames. Command display strings are
  passed through the same redactor. The unredacted `local-details.md` is
  opt-in (`--local-details`) and stays only in the raw dir.
- No self-merging; GitHub noreply identity only.

## Usage

Fixture tests (synthetic samples only; never runs mo/scour, never real paths):

```sh
python3 bench/mo-parity/test_mo_parity.py
```

Build merged scour first (serialized), only after reviewer merges land:

```sh
lockf -k /tmp/scour-build.lock bash -c \
  'cd implementations/swift-cpp && swift build -c release'
```

Collect (mo dry-runs FIRST, scour dry-run immediately after). The default load
gate refuses to start when 1-min load > 25; wait for a calmer window instead of
overriding it. Timings under heavy load are not a performance benchmark.

```sh
python3 bench/mo-parity/mo_parity.py collect \
  --out bench/results/mo-parity-$(date -u +%Y%m%dT%H%M%SZ)
```

Optional matching flags for scour:

- `--categories <comma list>` passes `--category` (use to include merged opt-in
  categories such as PR #17's v1.1 categories only when present in the merged
  tree — unknown ids exit 2).
- Root scope: the collector passes `--root` for each existing mo purge search
  root (from `~/.config/mole/purge_paths` if present, else `mo purge --help`
  defaults) plus `--include-global-caches`, which is the closest scour CLI
  match to mo's scope.
- Scour command is `scour clean --json --include-global-caches …` with **no**
  `--apply`, `--path`, or `--selection-file`.

Render the redacted scorecard (optionally also writes unredacted
`local-details.md` in the raw dir when `--local-details` is passed):

```sh
python3 bench/mo-parity/mo_parity.py report \
  --raw bench/results/mo-parity-<timestamp> \
  --out bench/mo-parity/REPORT.md \
  [--local-details]
```

## What the comparison records

- Per command: exact argv (local only / redacted placeholder in report),
  timestamps, duration, return code, timeout flag, load 1/5/15 before/after,
  disk free before/after.
- Headline: mo proposed items/bytes by origin (`mo-clean`, `mo-purge`,
  `mo-installer`), unknown-size count, dominated preview rows (`counted under`),
  scour total/reclaimable/skipped/nested, matches split into **safe overlap**
  vs **refused by scour**, mo-only, scour-only safe/unsafe.
- Per category: mo items/bytes vs scour items/safe bytes, overlap, mo-only,
  scour-only safe.
- Reason grouping for differences:
  - mo Trash default (mo defaults to Trash; scour never defaults to Trash)
  - missing merged category (cites PR #17 v1.1 / PR #20 #5 / PR #24 #6 when not
    in the merged set at run time)
  - mo broader general app/browser/system cleanup (out of scour dev scope)
  - `scour-not-listed` inside a supported category/scope → concrete gap
    candidate, distinguished from matched items **correctly refused** by scour
    guards (dirty git, fresh build, protected, unknown age, running app, etc.)
  - scour-only opt-in categories or items mo dry-runs did not report
- mo's human sizes are base-10 and rounded; scour bytes are exact allocated
  bytes, so byte comparisons are approximate by design.

## Files

- `mo_parity.py` — collector + parsers + diff/classification + redacted/local
  report renderer.
- `test_mo_parity.py` — fixture tests (parsers, containment matching, refusal
  accounting, redaction leak check, high-load warning, safety gate).
- `fixtures/` — synthetic sample outputs (`/Users/example/...` only).

## Phase 2 scorecard (2026-12-17)

The first real back-to-back dry-run comparison (mo 1.76.0 vs scour built from
merged `origin/main` `b4d24ed`) is in [`REPORT.md`](REPORT.md). It is the
redacted scorecard only: raw outputs stayed in a local untracked directory,
no `--apply`/`--yes`/deletion ran, and the uninstaller was excluded by design.

Harness update notes from that run:
- mo purge prints `~/...` paths; the parser now expands them against the run's
  HOME so overlap with scour's absolute paths is detected.
- One scour ancestor can cover multiple mo descendant rows (for example, mo
  lists individual files under a directory scour reports once); ancestor
  matches may be reused while exact matches stay one-to-one.
- Category inference covers all merged main ids (`browser-cache`, `installer`,
  `ios-backup`, `time-machine-snapshot`, `orphan-leftover`).
- Redacted reports scrub paths, usernames, bundle ids, device ids and app
  names from free-text reasons; per-command load/disk/timing and run caveats
  are rendered from metadata.

Fixture tests: `python3 bench/mo-parity/test_mo_parity.py` — 24 passed, 0 failed
(after Dec 19 review fixes; originally 21 passed for the Dec 17 run).
