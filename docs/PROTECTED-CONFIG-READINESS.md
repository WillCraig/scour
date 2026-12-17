# Protected-list config + canary readiness (trail #14/#4 follow-up)

Status: **prep only — dry-run/report-only, no real `--apply` has been run.**
The live `~/.config/scour/config.toml` is **not** written by this change.

## Proposed protected paths

See [`docs/protected.example.toml`](protected.example.toml) for a starter
configuration covering active workspaces (`~/Developer`, `~/actions-runner`),
T3 state (`~/.t3`), CoreSimulator/DeviceSupport, sensitive `~/Library/Caches`
entries, credentials/config, and package-store metadata. Will should trim or
extend this list before installing it at `~/.config/scour/config.toml`.

Protected-path behavior per `docs/SPEC.md`:
- A protected path and everything inside it are never deleted.
- A candidate that *contains* a protected path is skipped.
- `scour doctor --json` warns when the protected list is empty.

## Readiness checklist (all steps required before any real deletion)

1. **Install reviewed config** at `~/.config/scour/config.toml` (Will only).
2. **Fresh dry-run scan** (report-only; default dry-run, no `--apply`):
   ```sh
   scour doctor --json
   scour scan --json --root "$HOME/Developer"
   ```
   Confirm `config` check is `ok` with the expected protected-path count,
   and confirm protected paths are refused (`safe: false`, protected reason).
3. **Fresh dry-run clean preview, report-only**:
   ```sh
   scour clean --json --root "$HOME/Developer"
   ```
   Verify `"mode": "dry-run"`, `freed_bytes == 0`, and review every item's
   `safe`, `reason`, `contained_by`, and nested containment-family verdicts.
4. **Exact selection**: write a selection file listing only the exact paths
   Will approved (or a single explicitly approved category), then run a
   path-only preview of that same selection file:
   ```sh
   scour clean --json --selection-file /path/to/approved-selection.json
   ```
   Confirm the preview's selected set matches the intended paths exactly.
5. **Will's explicit go gate**: Will reviews the fresh dry-run totals and
   exact selection, and explicitly authorizes the `--apply` invocation.
   Until then, no `--apply` is run against any real path.
6. **Canary apply** (only after step 5): run the exact approved selection
   with `--apply`, then re-scan/confirm protected and booted/running items
   survived. Stop immediately on any refusal or unexpected event.

## Forbidden until Will's explicit go

- No real-path `clean --apply`.
- No manual deletion of caches/Trash/DerivedData/CoreSimulator/Library state.
- No `tmutil` deletion or Trash emptying.
- No merging destructive-category PRs without Will's review.
