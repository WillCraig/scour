# scour Specification

This document defines the **contract** every implementation of scour must satisfy. v1 (Swift + C++) and v2 (Blood) are both tested against it as black boxes, so the same command line must produce the same JSON and the same safety behavior.

- Binary name: `scour`
- Platform: macOS (Apple Silicon first)
- Contract version: `schema_version: 1`

## Commands

| Command | Purpose |
|---|---|
| `scour scan` | Find reclaimable items and report sizes. Never modifies anything. |
| `scour clean` | Same discovery as `scan`, then delete the safe items **only if `--apply` is given**. Dry run by default. |
| `scour doctor` | Check the environment: config file validity, protected paths, `git` availability, Full Disk Access, free disk space, and known category locations. Never modifies anything. |

Running `scour` with no command prints help and exits `0`. `scour --version` prints the version and exits `0`.

## Flags

| Flag | Applies to | Meaning |
|---|---|---|
| `--json` | `scan`, `clean`, `doctor` | Emit the JSON schema below on stdout instead of the human-readable table. |
| `--category <list>` | `scan`, `clean` | Comma-separated category ids to include. Default: all enabled categories. |
| `--older-than <days>` | `scan`, `clean` | Only consider items whose newest modification time is at least `<days>` old. Default depends on category (see below); `0` means no age filter. An explicit value `> 0` excludes items (including unknown-age items, which cannot prove they are old enough); category defaults instead list too-recent items as `safe: false`. |
| `--root <dir>` | `scan`, `clean` | Root directory to scan for project-local artifacts. May be repeated, and may be combined with positional roots. Default: config `roots`, else `~/Developer`. The named roots **confine** discovery (see scope below and invariant 6). |
| `<root>` (positional) | `scan`, `clean` | Positional root directory or directories, equivalent to `--root` (e.g. `scour scan ~/Developer`). Must follow the command. |
| `--include-global-caches` | `scan`, `clean` | Also discharge *global scope*: known cache/DerivedData locations under `$HOME`, scratch dirs and secondary worktrees outside the named roots. Without it (and without `include_global_caches = true` in config), discovery is confined to the named roots and `--apply` refuses to delete anything outside them. Listing a global-only category with `--category` does **not** imply this opt-in. The pnpm store stays prune-only even with the opt-in. |
| `--fresh-build-days <days>` | `scan`, `clean` | Minimum age (whole days) for `derived-data`/`swift-build`/`rust-target` items to be safe by default. Default: config `[age] fresh_build_days`, else `1`. An explicit `--older-than` overrides it. |
| `--apply` | `clean` | Actually delete. Without it, `clean` reports what *would* be deleted. |
| `--config <path>` | all | Config file path. Default: `~/.config/scour/config.toml`. |

Unknown flags or categories are errors: print a message to stderr and exit `2`.

**Scope.** Every item belongs to exactly one scope. *Root scope* items lie inside a named root (a `--root`/positional root, or a config root when none is given). *Global scope* items lie outside every named root at a known location: DerivedData and package caches under `$HOME`, scratch clones under a `scratch_dirs` entry outside the roots, and secondary git worktrees outside the roots. Global scope is discovered and deletable only with the explicit opt-in above; the human-readable output groups items by scope, and `summary.by_scope` reports per-scope totals. When a named root covers `$HOME` (e.g. `--root ~`), global locations inside it are root scope.

### Exit codes

| Code | Meaning |
|---|---|
| `0` | Success. |
| `1` | Completed with partial failures (e.g. some items could not be read or deleted; details in `errors`). |
| `2` | Usage or config error. |

## Category ids

| Id | Covers | Default `--older-than` |
|---|---|---|
| `derived-data` | `~/Library/Developer/Xcode/DerivedData/*` *(global scope)* | 1* |
| `xcresult` | `.xcresult` bundles anywhere under roots | 0 |
| `swift-build` | SwiftPM `.build/` directories | 1* |
| `rust-target` | Cargo `target/` directories (sibling `Cargo.toml` required) | 1* |
| `node-modules` | `node_modules/` (sibling `package.json` required) | 0 |
| `next-build` | `.next/` directories (sibling `package.json` or `next.config.*` required) | 0 |
| `git-worktree` | Stale git worktrees | 14 |
| `scratch-clone` | Clean scratch clones, e.g. under `~/Developer/t3-runs` | 14 |
| `homebrew-cache` | `~/Library/Caches/Homebrew` *(global scope)* | 0 |
| `cargo-cache` | `~/.cargo/registry/cache`, `~/.cargo/git/checkouts` *(global scope)* | 0 |
| `npm-cache` | `~/.npm/_cacache` *(global scope)* | 0 |
| `pnpm-store` | pnpm store (`~/Library/pnpm/store` or as reported by `pnpm store path`) *(global scope, prune-only: never `safe`, never wholesale-deleted; reclaim via `pnpm store prune`)* | 0 |
| `python-cache` | `uv` cache (`~/.cache/uv`), pip cache (`~/Library/Caches/pip`) *(global scope)* | 0 |
| `simulator` | *(Phase 1.5, opt-in)* unavailable CoreSimulator devices/runtimes via `xcrun simctl` | 0 |

\* Fresh-build guard: `derived-data`, `swift-build`, and `rust-target` items younger than the fresh-build minimum (config `[age] fresh_build_days`, default **1 day**; `--fresh-build-days` overrides; an explicit `--older-than` overrides both) are listed but never `safe` by default — an actively building project must not look reclaimable. Their whole-day age `0` therefore fails the default gate; age `1` passes.

Project-local artifacts (`swift-build`, `rust-target`, `node-modules`, `next-build`) are only reported when the marker file that identifies them is present, so an unrelated directory named `target` or `.build` is not mistaken for build output.

## JSON output schema

All sizes are **allocated bytes on disk** (not apparent size). All paths are absolute. Timestamps are RFC 3339 UTC.

### `scan` and `clean`

```json
{
  "schema_version": 1,
  "tool": { "name": "scour", "version": "0.1.0", "implementation": "swift-cpp" },
  "command": "scan",
  "mode": "report",
  "generated_at": "2026-12-11T16:00:00Z",
  "roots": ["/Users/willy/Developer"],
  "filters": { "categories": ["derived-data", "swift-build"], "older_than_days": 0, "include_global_caches": false },
  "summary": {
    "item_count": 3,
    "total_bytes": 12884901888,
    "reclaimable_bytes": 11811160064,
    "skipped_bytes": 1073741824,
    "freed_bytes": 0,
    "by_category": {
      "derived-data": { "item_count": 2, "bytes": 9663676416 },
      "swift-build": { "item_count": 1, "bytes": 3221225472 }
    }
  },
  "items": [
    {
      "path": "/Users/willy/Library/Developer/Xcode/DerivedData/Cadentri-abc123",
      "category": "derived-data",
      "bytes": 6442450944,
      "file_count": 48213,
      "age_days": 3,
      "safe": true,
      "reason": "Xcode DerivedData; regenerated on next build"
    },
    {
      "path": "/Users/willy/Developer/measure/.build",
      "category": "swift-build",
      "bytes": 1073741824,
      "file_count": 9120,
      "age_days": 40,
      "safe": false,
      "reason": "protected by config rule ~/Developer/measure"
    }
  ],
  "errors": []
}
```

Field definitions:

| Field | Type | Meaning |
|---|---|---|
| `schema_version` | integer | `1` for this contract. |
| `tool.name` | string | Always `"scour"`. |
| `tool.version` | string | Implementation version. Ignored by contract comparison. |
| `tool.implementation` | string | `"swift-cpp"` or `"blood"`. Ignored by contract comparison. |
| `command` | string | `"scan"` or `"clean"`. |
| `mode` | string | `"report"` for `scan`; `"dry-run"` for `clean` without `--apply`; `"apply"` for `clean --apply`. |
| `generated_at` | string | Run timestamp. Ignored by contract comparison. |
| `roots` | string[] | Resolved scan roots. |
| `filters` | object | Effective category list and age filter. |
| `summary.item_count` | integer | Number of items listed (including contained items). |
| `summary.total_bytes` | integer | Sum of `bytes` over all **non-contained** items. A contained item's bytes are already included in its ancestor's `bytes`, so counting both would double-count (see `contained_by`). |
| `summary.reclaimable_bytes` | integer | Sum of `bytes` over non-contained items with `safe: true`. |
| `summary.skipped_bytes` | integer | Sum of `bytes` over non-contained items with `safe: false`. |
| `summary.freed_bytes` | integer | Bytes actually deleted over non-contained items (only non-zero in `apply` mode). |
| `summary.by_category` | object | Per-category `item_count` and `bytes` over non-contained items. |
| `summary.by_scope` | object | Per-scope (`root`/`global`) `item_count` and `bytes` over non-contained items. Absent scopes are omitted. |
| `filters.include_global_caches` | boolean | Effective global-scope opt-in (CLI flag or config) for this run. |
| `items[].path` | string | Absolute path of the item. |
| `items[].category` | string | One of the category ids above. |
| `items[].bytes` | integer | Allocated size on disk. |
| `items[].file_count` | integer | Number of regular files (and bundles counted as their contents). |
| `items[].age_days` | integer | Whole days since the newest modification time inside the item. `-1` means the age is **unknown** (zero/missing newest mtime); unknown-age items are always `safe: false`. |
| `items[].scope` | string | `"root"` if the item is inside a named root, else `"global"` (known cache/worktree locations; requires the global opt-in). |
| `items[].contained_by` | string | *(only when nested)* Path of the nearest ancestor candidate containing this item (e.g. a clone's `.build`). Contained items are excluded from every `summary` byte total; in `apply` mode they are deleted with (and counted through) their ancestor when the ancestor is deleted, otherwise judged on their own merits. |
| `items[].prune_only` | boolean | *(only when true)* The item must be reclaimed with its tool's own prune command (`pnpm store prune` for `pnpm-store`), never by wholesale deletion. Such items are always `safe: false`; their reclaimable size is prune-bounded and unknown, so their `bytes` are reported (store size) but never counted as reclaimable. |
| `items[].safe` | boolean | `true` if the item is eligible for deletion. |
| `items[].reason` | string | Human-readable explanation, especially when `safe: false` (protected, dirty git, unpushed commits, too recent, symlink, crosses mount). Wording may differ between implementations; contract tests compare `safe`, not `reason`. |
| `items[].deleted` | boolean | *(apply mode only)* whether the item was deleted. |
| `errors` | object[] | `{ "path": string, "message": string }` entries for unreadable or failed paths. |

`items` is sorted by `path` (byte order) so output is deterministic across implementations.

### `doctor`

```json
{
  "schema_version": 1,
  "tool": { "name": "scour", "version": "0.1.0", "implementation": "swift-cpp" },
  "command": "doctor",
  "generated_at": "2026-12-11T16:00:00Z",
  "checks": [
    { "name": "config", "status": "ok", "detail": "~/.config/scour/config.toml loaded, 2 protected paths" },
    { "name": "git", "status": "ok", "detail": "git 2.x found" },
    { "name": "full-disk-access", "status": "warn", "detail": "some Library paths unreadable" },
    { "name": "disk-free", "status": "ok", "detail": "52 GB free on /" }
  ],
  "errors": []
}
```

`status` is one of `"ok"`, `"warn"`, `"fail"`.

Doctor honesty rules: an **empty protected list** (including a missing config file, where defaults protect nothing) makes the `config` check `"warn"` with an explicit WARNING detail — silence would imply protection that does not exist. The `full-disk-access` check is explicitly **shallow** (top-level directory listings only) and its detail must say so; deeper TCC denials can still surface as per-path scan errors. Until simulator discovery ships (v1.1, #4), doctor carries a `simulator` check at `"warn"` rather than letting the category silently report zero items.

## Target categories for v1

### 1. Build artifacts

- Xcode `DerivedData`
- `.xcresult` bundles
- SwiftPM `.build`
- Rust `target/`
- JS `node_modules` and `.next`

These are regenerated by the next build, so the main risks are deleting something currently in use or something under a protected path.

### 2. Git and agent hygiene

- Stale git worktrees (registered in another repo's `.git/worktrees`, older than *N* days).
- Clean scratch clones older than *N* days (for example `~/Developer/t3-runs`).

**Strict guard:** an item in this group is only `safe` if **all** of the following hold:

1. `git status --porcelain` (including untracked files) is empty.
2. There are no unpushed commits (no commits reachable from local branches that are not on any remote-tracking branch; a repo with no remote is treated as unpushed).
3. No stash entries exist.
4. For worktrees, the same checks run inside the worktree.
5. The item is older than the age threshold.

If any git command fails or times out, the item is `safe: false`. Removal of stale worktrees goes through `git worktree remove` (or an equivalent that also prunes the administrative entry) rather than a raw delete, so the parent repo's worktree list stays consistent.

### 3. Package and tool caches

- Homebrew cache
- Cargo registry and git caches
- `pnpm` store and `npm` cache
- `uv` and `pip` caches

Where the tool offers its own cleanup command (`brew cleanup`, `pnpm store prune`, `uv cache prune`), scour may call it instead of deleting files directly, and reports the freed bytes.

**pnpm store exception (normative):** the store is *prune-only*. It is never `safe` and never wholesale-deleted (`rm` of the store breaks integrity for every pnpm project). Scans report the store's size with `prune_only: true` and a reason prescribing `pnpm store prune`; its reclaimable bytes are whatever prune frees — prune-bounded and not knowable from the store size alone — so they are never counted in `reclaimable_bytes`. v1 reports and prescribes; it does not invoke `pnpm store prune` itself (freed bytes would require parsing tool output).

### 4. Optional / Phase 1.5: CoreSimulator

- Prune unavailable simulators and runtimes via `xcrun simctl` (`simctl delete unavailable`, runtime listing).
- Opt-in only (`--category simulator`), because these are managed by Xcode.
- **Do not sum `CoreDevice/DeviceFS` virtual mounted sizes as real disk usage.** Those mounts report virtual sizes that do not correspond to space actually used on disk. Report only real allocated bytes, or skip the path and note it.

## Hard safety invariants

1. **Dry run by default.** `scour clean` never deletes anything unless `--apply` is passed.
2. **Protected paths.** Paths listed in config are never deleted, and neither is anything inside them. A candidate that *contains* a protected path is also skipped.
3. **Never delete dirty or unpushed git state.** Any item that is, contains, or belongs to a repository with uncommitted changes, untracked files, stashes, or unpushed commits is `safe: false`.
4. **Never follow symlinks when deleting.** Symlinks are unlinked, never traversed. A symlink that points into a protected path does not make the target deletable, and a symlinked candidate itself is never followed.
5. **Never cross mount points or APFS firmlinks blindly.** Scanning stays on the starting volume unless explicitly configured; firmlinked system paths are not descended into.
6. **Never operate outside the named scope.** By default discovery is confined to the named roots (root scope) and `--apply` refuses to delete anything outside them. Global-scope candidates (known cache/DerivedData locations, out-of-root worktrees/scratch dirs) are discovered and deletable only with the explicit opt-in (`--include-global-caches` or `include_global_caches = true`), and even then only at known global locations; the deletion-time re-check enforces the same confinement. `/`, `~`, `~/Developer`, and similar top-level directories can never be items themselves.
7. **Re-check at deletion time.** In `apply` mode, safety guards are re-evaluated immediately before each deletion, in case state changed since the scan.
8. **Fail closed.** Any error while checking safety marks the item `safe: false`. In particular, a zero/missing newest modification time means the age is *unknown* (`age_days: -1`): unknown age never passes an age gate, is excluded by any explicit `--older-than > 0`, and is unsafe under every category default.

## Configuration

Default location: `~/.config/scour/config.toml`

```toml
# Roots scanned for project-local artifacts (these confine discovery
# unless include_global_caches is enabled)
roots = ["~/Developer"]

# Explicit opt-in to global scope: known caches/DerivedData under $HOME
# and out-of-root worktrees/scratch dirs. Default false. The CLI flag
# --include-global-caches ORs with this setting.
include_global_caches = false

# Never deleted, along with everything inside them
protected = [
  "~/Developer/measure",
  "~/Developer/awake",
]

# Directories treated as scratch space for the scratch-clone category
scratch_dirs = ["~/Developer/t3-runs"]

[age]
git_worktree_days = 14
scratch_clone_days = 14
# Minimum age for DerivedData/.build/target to be safe by default
fresh_build_days = 1

[categories]
# Disable categories by id
disabled = []
```

A missing config file is fine; defaults apply. An invalid config file is an error (exit `2`).
