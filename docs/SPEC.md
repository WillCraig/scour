# scour Specification

This document defines the **contract** the scour implementation must satisfy. The current implementation is pure Blood (`tool.implementation: "blood"`); the retired Swift + C++ v1 engine (`"swift-cpp"`) satisfied the same contract and was tested against it as a black box, so the same command line produces the same JSON and safety behavior.

- Binary name: `scour`
- Platform: macOS (Apple Silicon first)
- Contract version: `schema_version: 1`

## Commands

| Command | Purpose |
|---|---|
| `scour` | Scan with built-in defaults, show a grouped summary, ask once, move safe items to Trash. Non-TTY: dry run. |
| `scour scan` | Find reclaimable items and report sizes. Never modifies anything. Alias of a dry-run preview for the legacy scan defaults. |
| `scour clean` | Same discovery as `scan`, then delete the safe items **only if `--apply`/`--yes` is given**. Dry run by default. |
| `scour undo` | Restore items the last run moved to Trash, when they are still there. |
| `scour deep` | Extra buckets (simulators, worktrees, Docker/Colima review-only). |
| `scour analyze` | Read-only largest-paths tree over a target path. Never modifies anything; no deletion from within analyze. |
| `scour doctor` | Check the environment: config file validity, protected paths, `git` availability, Full Disk Access, free disk space, and known category locations. Never modifies anything. |
| `scour optimize <task>` | Run one named maintenance task (issue #7). Dry run by default; `--apply` required to mutate cache tasks. Privileged/system-managed tasks are report-only. Never invokes sudo. |
| `scour status` | Read-only status readout: local disk volumes + free space, memory pressure, CPU load averages, battery (when present), thermal state (when exposed), and top scan-engine pressure sources. Never modifies anything; no daemon/polling/notifications; no sudo. |

Running `scour` with no command scans and offers to clean. Non-interactive stdout/stdin never prompts: plain `scour` is a dry run. `scour --help` prints short help; `scour help --all` prints every flag. `scour --version` prints the version and exits `0`.

## Flags

| Flag | Applies to | Meaning |
|---|---|---|
| `--json` | `scan`, `clean`, `doctor`, `status` | Emit the JSON schema below on stdout instead of the human-readable table. |
| `--category <list>` | `scan`, `clean` | Comma-separated category ids to include. Default: all enabled categories. |
| `--older-than <days>` | `scan`, `clean` | Only consider items whose newest modification time is at least `<days>` old. Default depends on category (see below); `0` means no age filter. An explicit value `> 0` excludes items (including unknown-age items, which cannot prove they are old enough); category defaults instead list too-recent items as `safe: false`. |
| `--root <dir>` | `scan`, `clean` | Root directory to scan for project-local artifacts. May be repeated, and may be combined with positional roots. Default: config `roots`, else `~/Developer`. The named roots **confine** discovery (see scope below and invariant 6). |
| `<root>` (positional) | `scan`, `clean` | Positional root directory or directories, equivalent to `--root` (e.g. `scour scan ~/Developer`). Must follow the command. |
| `--include-global-caches` | `scan`, `clean` | Also discharge *global scope*: known cache/DerivedData locations under `$HOME`, scratch dirs and secondary worktrees outside the named roots. Without it (and without `include_global_caches = true` in config), discovery is confined to the named roots and `--apply` refuses to delete anything outside them. Listing a global-only category with `--category` does **not** imply this opt-in. The pnpm store stays prune-only even with the opt-in. |
| `--fresh-build-days <days>` | `scan`, `clean` | Minimum age (whole days) for `derived-data`/`swift-build`/`rust-target` items to be safe by default. Default: config `[age] fresh_build_days`, else `1`. An explicit `--older-than` overrides it. |
| `--top <n>` | `analyze` | Max children kept per tree level, largest first (`1`–`100`, default `10`). Out-of-range values are usage errors (exit `2`). |
| `--depth <n>` | `analyze` | Max tree depth (`0`–`10`, default `3`); `0` reports only the target aggregate. Out-of-range values are usage errors (exit `2`). |
| `<path>` (positional) | `analyze` | The single target path to explore (default: current directory). `--root <dir>` is accepted as a synonym. |
| `--apply` on `analyze` | `analyze` | Always a usage error (exit `2`): analyze is report-only in this slice. |
| `--apply` | `clean` | Actually remove items. Without it, `clean` reports what *would* be removed. By default removal **moves items to the user's Trash** (recoverable); see `--permanent`. |
| `--permanent` | `clean` | Hard-delete instead of trashing. Without it, `clean --apply` moves each removed item to Trash via `FileManager.trashItem`, so a mistaken clean can be undone from Trash. Trashed bytes still occupy disk until Trash is emptied, so they are reported as `trashed_bytes`/`disposition: "trashed"` and **never** as freed. Exceptions that cannot be trashed: `git-worktree` items always go through `git worktree remove` (Trash cannot unregister the worktree from its parent repo, so a trashed worktree would leave a stale registration) and `simulator`/`xctest-device` items through `simctl delete` (CoreSimulator-managed registrations, same reason); items in category `trash` are already in Trash, so removing them is always the permanent step. Those tool-mediated/`trash`-category removals count as freed, as before. `--permanent` on any other command is a usage error (exit `2`); every safety guard (scope, protection, git state, deletion-time re-check, selection) refuses a trash exactly where it refused a deletion. |
| `--progress` | `scan`, `clean` | Emit NDJSON progress events on **stderr** (see "Progress stream" below). Stdout is unchanged: with `--json` it still carries exactly one JSON document. Without `--progress`, no events are emitted and behavior is byte-identical to before. |
| `--clear-simulators` | `clean` | Opt-in full simulator clear (issue #61), dry-run by default: with `--apply` clears simulators through `simctl` only, in order `shutdown all`, `delete all`, `delete unavailable`, `runtime delete all`; without `--apply` reports device count, runtimes, and CoreSimulator size and runs no mutation. Cannot be enabled by config; cannot be combined with `--permanent`, `--progress`, selections, or scan flags. See "Full simulator clear" below. |
| `--selection-file <path>` | `clean` | Explicit non-interactive selection for this clean (see "Selection" below). Malformed selection input exits `2` and deletes nothing. |
| `--path <path>` | `clean` | One explicitly selected item path. Repeatable; equivalent to adding the path to a selection file's `paths`. |
| `--config <path>` | all | Config file path. Default: `~/.config/scour/config.toml`. |

Unknown flags or categories are errors: print a message to stderr and exit `2`. `--progress`, `--selection-file`, and `--path` on `doctor`, and `--selection-file`/`--path` on `scan`, are usage errors (exit `2`). `--top`/`--depth` are only valid for `analyze`; `--category`/`--older-than`/`--include-global-caches`/`--fresh-build-days`/`--progress`/`--selection-file`/`--path`/`--apply` on `analyze` are usage errors (exit `2`). `--clear-simulators` is valid only on `clean` and is a usage error (exit `2`) on every other command or when combined with `--permanent`, `--progress`, `--selection-file`, `--path`, `--category`, `--older-than`, `--root`, `--include-global-caches`, or `--fresh-build-days`.

**Scope.** Every item belongs to exactly one scope. *Root scope* items lie inside a named root (a `--root`/positional root, or a config root when none is given). *Global scope* items lie outside every named root at a known location: DerivedData and package caches under `$HOME`, scratch clones under a `scratch_dirs` entry outside the roots, and secondary git worktrees outside the roots. Global scope is discovered and deletable only with the explicit opt-in above; the human-readable output groups items by scope, and `summary.by_scope` reports per-scope totals. When a named root covers `$HOME` (e.g. `--root ~`), global locations inside it are root scope.

### Exit codes

| Code | Meaning |
|---|---|
| `0` | Success. |
| `1` | Completed with partial failures (e.g. some items could not be read or deleted; details in `errors`). |
| `2` | Usage or config error. |
| `3` | Refused for safety (for example `--permanent` without `--yes` when non-interactive). |

Exit `1` means the scan completed with skipped or unreadable paths (partial). Unreadable macOS privacy folders alone are not a crash.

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
| `simulator` | CoreSimulator devices (`~/Library/Developer/CoreSimulator/Devices/<UDID>`) *(global scope, v1.1 opt-in; never in the default set)* | 7 |
| `xctest-device` | XCTest devices (`~/Library/Developer/CoreSimulator/XCTestDevices/<UDID>`, `~/Library/Developer/Xcode/XCTestDevices/<UDID>`) *(global scope, v1.1 opt-in)* | 7 |
| `device-support` | iOS DeviceSupport versions (`~/Library/Developer/Xcode/iOS DeviceSupport/*`) *(global scope, v1.1 opt-in)* | 30 |
| `gradle-cache` | `~/.gradle/caches` *(global scope, v1.1 opt-in)* | 0 |
| `maven-cache` | `~/.m2/repository` *(global scope, v1.1 opt-in)* | 0 |
| `bun-cache` | `~/.bun/install/cache` *(global scope, v1.1 opt-in)* | 0 |
| `library-caches` | Per-app caches (`~/Library/Caches/*`, excluding `Homebrew`/`pip`, and excluding direct children owned by dedicated categories when those categories are enabled in the same scan: browser-cache dirs, Help/GeoServices, Cursor/Playwright MCP caches) *(global scope, v1.1 opt-in)* | 14 |
| `library-logs` | Per-app logs and top-level log files (`~/Library/Logs/*`, direct children: directories and regular files; excludes `JetBrains`/`Zed` when `dev-app-logs` is enabled in the same scan) *(global scope, v1.1 opt-in)* | 30 |
| `browser-cache` | Explicit per-browser cache directories only: Safari (`~/Library/Caches/com.apple.Safari`, `com.apple.Safari.SafeBrowsing`), Chrome (`~/Library/Caches/Google/Chrome`), Firefox (`~/Library/Caches/Firefox`), Arc (`~/Library/Caches/Arc`, `company.thebrowser.Browser`), plus extended cleanup (#67): GoogleUpdater `~/Library/Application Support/Google/GoogleUpdater/{crx_cache,updater.log.old,updater_history.jsonl.old}`, Chrome crash reports `~/Library/Application Support/Google/Chrome/Crashpad/completed/*.dmp`, and non-current Google Chrome framework version directories under the installed app's `Versions/`. Never history/cookies/sessions/logins/bookmarks or profile data beyond the named crash/cache dirs. A running browser is fail-closed: item is listed `safe: false` with "browser running; cache not touched" and skipped, re-checked at delete time. Chrome old versions additionally fail closed if the current version cannot be determined, the app bundle is a symlink/protected/unwritable, or the item is the current version. | `browser_cache_days` (0) |
| `trash` | Direct children of `~/.Trash` only (`~/.Trash` itself is never an item) *(global scope, opt-in: excluded from the default category set, requires explicit `--category trash`)*. No default rule: without an explicit `--older-than N` (`N > 0`) every item is `safe: false` (never blind-empty). With `N > 0`, only items with known age `>= N` are `safe`; younger/unknown-age/symlink/protected items are listed as skipped and left untouched. | none (explicit `--older-than > 0` required) |
| `installer` | `.dmg`/`.pkg`/`.iso` regular files directly in `~/Downloads` or `~/Desktop` *(global scope)*; file age + type only. Younger/symlink/protected/non-matching items are listed as skipped. | 30 |

The v1.1 and Mole-parity rows marked **double opt-in** (`app-support-caches`, `dev-app-caches`, `dev-app-logs`, `apple-caches`, `package-manager-purge`, plus simulator/xctest-device/device-support/gradle/maven/bun/library-caches/library-logs) are excluded from the default category set, so they are discovered only when the category is named explicitly (`--category …` or a selection category) *and* global scope is enabled (`--include-global-caches`/config, or a named root covering `$HOME`). Listing the category alone never pulls global locations into scope, exactly like the v1 global categories. Simulator/XCTest/DeviceSupport/library-cache rules in section 4 below are absolute: no flag (including `--older-than 0`) overrides them, though `--older-than <days>` larger than a category default tightens the age gate. Config `[age]` keys `simulator_days`, `xctest_device_days`, `device_support_days`, `library_caches_days`, `library_logs_days`, `app_support_caches_days`, `dev_app_caches_days`, `dev_app_logs_days`, `apple_caches_days`, `package_manager_purge_days`, `docker_desktop_days`, `colima_days`, and `browser_cache_days` set the defaults above. `browser-cache` and `installer` follow the global opt-in; `docker-desktop` and `colima` are report-only default categories (listed under global opt-in, never deletable). `trash` is **never default-on** — it is excluded from the default category set and requires explicit `--category trash` plus an explicit `--older-than N (> 0)` rule. `orphan-leftover` is likewise excluded from the default category set and requires explicit `--category orphan-leftover` plus the global opt-in.

For `trash` and `installer`, an explicit `--older-than N (> 0)` is the rule threshold rather than a pre-filter: non-matching items stay listed as `safe: false` (reported as skipped/left untouched) instead of being hidden. Trash has no default threshold; installers default to 30 days. Both categories are global scope and require `--include-global-caches` (or a named root covering the location).
| `orphan-leftover` | Direct children of the five enumerated user Library locations (`~/Library/Application Support`, `~/Library/Caches`, `~/Library/Preferences`, `~/Library/Containers`, `~/Library/LaunchAgents`) *(global scope, opt-in: excluded from the default category set, requires explicit `--category orphan-leftover`)* whose owning app is absent from both `/Applications` and `~/Applications`. **Explicitly NOT an uninstaller**: installed apps and their data are never touched. Ownership is inferred from the item's own name; only bundle-id-shaped names (`com.vendor.App`, with `.plist` stripped for Preferences/LaunchAgents) are ever deletable. Bare app-name items, `com.apple.*`, related/helper ids, exact or token-related installed app names, running apps (exact/related bundle id or name), symlinks, protected paths, and candidates evaluated while the app inventory is unreadable/incomplete fail closed (`safe: false`, skipped). Re-checked fresh at deletion time. | 0 |
| `app-support-caches` | Explicit enumerated Electron cache/log subdirectories under `~/Library/Application Support/<App>/` (`Cache`, `CachedData`, `Code Cache`, `GPUCache`, `GraphiteDawnCache`, `Dawn*Cache`, `ShaderCache`, `GrShaderCache`, `*crx_cache`, `logs`) for an enumerated app allowlist (Slack, Discord variants, VS Code/Code/VSCodium, Claude, Notion, Obsidian, Figma, Linear, Postman, Spotify, WhatsApp, Telegram, Signal, Hyper, GitHub Desktop, GitKraken, Mattermost, Insomnia, T3 Code) *(global scope, double opt-in)*. Never databases/preferences/sessions/IndexedDB/Local Storage. Running owning app refuses (`safe: false`), re-checked at delete time. | `app_support_caches_days` (14) |
| `dev-app-caches` | Explicit enumerated dev-app cache paths: Cursor (`~/Library/Application Support/Cursor/{Cache,CachedData,Code Cache,GPU/Dawn caches}`, `~/Library/Caches/Cursor`, `~/Library/Caches/cursor-compile-cache`), Playwright MCP (`~/Library/Caches/ms-playwright-mcp/mcp-chrome-*/Default/{Cache,Code Cache,GPU,Dawn caches}` only), Zed (`~/Library/Application Support/Zed/node/cache/*`), OpenCode (`~/.cache/opencode/{bin,models.json}`) *(global scope, double opt-in)*. Running owning app (including Chrome/Chromium for Playwright MCP) refuses, re-checked at delete time. | `dev_app_caches_days` (14) |
| `dev-app-logs` | Explicit enumerated dev-app logs: JetBrains (`~/Library/Logs/JetBrains/*`), Cursor agent worker (`~/Library/Application Support/Cursor/User/globalStorage/anysphere.cursor-agent-worker/*.log`), Zed (`~/Library/Logs/Zed`) *(global scope, double opt-in)*. Running owning app refuses. | `dev_app_logs_days` (30) |
| `apple-caches` | Explicit enumerated small Apple cache buckets: `~/Library/Caches/com.apple.helpd`, `~/Library/Caches/GeoServices`, `~/Library/Application Support/CrashReporter/*.plist`, CrashReporter logs under `~/Library/Logs/CrashReporter` and `/Library/Logs/CrashReporter` *(global scope, double opt-in)*. System `/Library` paths are listed but refused `safe: false` (never uses sudo). Running owning process refuses where applicable. | `apple_caches_days` (14) |
| `package-manager-purge` | Explicit enumerated tool caches/logs: Bundler `~/.bundle/cache/*`, gem `~/.gem/specs`, `~/.gem/ruby/*/{cache,specs}`, npm `~/.npm/_logs/*.log` *(global scope, double opt-in)*; running owning tool refuses. `report_only_summary.package_manager_purge.tools` lists pnpm/Corepack/bun/pip/Go/gh/npm with command, path, and `would_reclaim: "unknown"`; dry-run never invokes any purge command and no sudo is used. | `package_manager_purge_days` (14) |
| `docker-desktop` | `~/Library/Containers/com.docker.docker/Data` *(global scope, report-only, default category list)*. Always `safe: false`, never deleted even with `--apply` or explicit `--path`; no sudo; deletion is a separate future decision. | `docker_desktop_days` (14) |
| `colima` | `~/.colima/_lima` *(global scope, report-only, default category list)*. Always `safe: false`, never deleted even with `--apply` or explicit `--path`; no sudo; deletion is a separate future decision. | `colima_days` (14) |

\* Fresh-build guard: `derived-data`, `swift-build`, and `rust-target` items younger than the fresh-build minimum (config `[age] fresh_build_days`, default **1 day**; `--fresh-build-days` overrides; an explicit `--older-than` overrides both) are listed but never `safe` by default — an actively building project must not look reclaimable. Their whole-day age `0` therefore fails the default gate; age `1` passes.

Project-local artifacts (`swift-build`, `rust-target`, `node-modules`, `next-build`) are only reported when the marker file that identifies them is present, so an unrelated directory named `target` or `.build` is not mistaken for build output.

## JSON output schema

All sizes are **allocated bytes on disk** (not apparent size). All paths are absolute. Timestamps are RFC 3339 UTC.

### `scan` and `clean`

```json
{
  "schema_version": 1,
  "tool": { "name": "scour", "version": "0.1.0", "implementation": "blood" },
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
    "trashed_bytes": 0,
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
| `tool.implementation` | string | `"blood"` (the retired v1 engine reported `"swift-cpp"`). Ignored by contract comparison. |
| `command` | string | `"scan"` or `"clean"`. |
| `mode` | string | `"report"` for `scan`; `"dry-run"` for `clean` without `--apply`; `"apply"` for `clean --apply`. |
| `generated_at` | string | Run timestamp. Ignored by contract comparison. |
| `roots` | string[] | Resolved scan roots. |
| `filters` | object | Effective category list and age filter. |
| `summary.item_count` | integer | Number of items listed (including contained items). |
| `summary.total_bytes` | integer | Sum of `bytes` over all **non-contained** items. A contained item's bytes are already included in its ancestor's `bytes`, so counting both would double-count (see `contained_by`). |
| `summary.reclaimable_bytes` | integer | Sum of `bytes` over non-contained items with `safe: true`. |
| `summary.skipped_bytes` | integer | Sum of `bytes` over non-contained items with `safe: false`. |
| `summary.freed_bytes` | integer | Bytes actually **permanently** deleted (space reclaimed), each physical byte counted once: permanently deleted non-contained items plus contained items deleted on their own whose ancestor was **not** deleted. A contained item deleted through its ancestor adds `0` (already inside the ancestor's bytes). Trashed items contribute `0` here. Only non-zero in `apply` mode. |
| `summary.trashed_bytes` | integer | *(additive, schema 1)* Bytes moved to Trash by this run, counted with the same once-only containment rule as `freed_bytes`. These bytes are **not freed** — they occupy disk until the user empties Trash — and are reported separately so no output ever claims space was reclaimed when it was only trashed. `0` outside `apply` mode and under `--permanent`. |
| `filters.permanent` | boolean | *(additive, schema 1)* Whether `--permanent` was given (`clean`); `false` means `--apply` trashes by default. |
| `summary.by_category` | object | Per-category `item_count` and `bytes` over non-contained items. |
| `summary.by_scope` | object | Per-scope (`root`/`global`) `item_count` and `bytes` over non-contained items. Absent scopes are omitted. |
| `filters.include_global_caches` | boolean | Effective global-scope opt-in (CLI flag or config) for this run. |
| `items[].path` | string | Absolute path of the item. |
| `items[].category` | string | One of the category ids above. |
| `items[].bytes` | integer | Allocated size on disk. |
| `items[].file_count` | integer | Number of regular files (and bundles counted as their contents). |
| `items[].age_days` | integer | Whole days since the newest modification time inside the item. `-1` means the age is **unknown** (zero/missing newest mtime); unknown-age items are always `safe: false`. |
| `items[].scope` | string | `"root"` if the item is inside a named root, else `"global"` (known cache/worktree locations; requires the global opt-in). |
| `items[].contained_by` | string | *(only when nested)* Path of the nearest ancestor candidate containing this item (e.g. a clone's `.build`). Contained items are excluded from `summary` byte totals (except `freed_bytes`, above); in `apply` mode they are deleted with (and counted through) their ancestor when the ancestor is deleted, otherwise judged on their own merits — subject to the containment family rule (invariant 9). |
| `items[].prune_only` | boolean | *(only when true)* The item must be reclaimed with its tool's own prune command (`pnpm store prune` for `pnpm-store`), never by wholesale deletion. Such items are always `safe: false`; their reclaimable size is prune-bounded and unknown, so their `bytes` are reported (store size) but never counted as reclaimable. |
| `items[].report_only` | boolean | *(only when true)* The item belongs to a report-only category (`ios-backup`, `time-machine-snapshot`, `docker-desktop`, `colima`). Report-only items are always `safe: false`, are never selected or deleted even with `--apply`/explicit path selection, and contribute to skipped bytes while also summarized under `report_only_summary`. |
| `items[].simulator` | object | *(simulator/xctest-device items only)* State evidence behind the verdict: `{ "udid": string, "state": string \| null, "state_known": boolean, "last_used_at": string \| null, "runtime": string \| null, "name": string \| null }`. `state` is the `simctl` state verbatim; `null` with `state_known: false` means simctl did not report the device and the item is unsafe (fail-closed). `last_used_at` is RFC 3339 UTC. Absent for all other categories. |
| `items[].safe` | boolean | `true` if the item is eligible for deletion. For nested items this is the *effective* verdict after the containment family rule (invariant 9): a containment family (an item plus everything joined to it by `contained_by`) is safe only if every member is safe on its own merits. |
| `items[].reason` | string | Human-readable explanation, especially when `safe: false` (protected, dirty git, unpushed commits, too recent, symlink, crosses mount). Wording may differ between implementations; contract tests compare `safe`, not `reason`. |
| `items[].owner_app_name` | string \| null | *(orphan-leftover only)* Inferred owning app name (last bundle-id component, or the bare item name), for human audit. |
| `items[].owner_bundle_id` | string \| null | *(orphan-leftover only)* Inferred owning bundle id; `null` when the name is only a bare app name (never deletable). |
| `items[].match_basis` | string | *(orphan-leftover only)* `"bundle-id"` (exact bundle-id correspondence) or `"app-name"` (ambiguous/skipped). |
| `items[].deleted` | boolean | *(apply mode only)* whether the item was removed from its original location (trashed, permanently deleted, or tool-removed). Kept for schema-1 compatibility; use `disposition` for *how* it was removed. |
| `items[].disposition` | string | *(apply mode only, when removed; additive, schema 1)* `"trashed"` (in Trash, recoverable, bytes not freed), `"deleted"` (permanently removed), `"worktree-removed"` (via `git worktree remove`), or `"simulator-deleted"` (via `simctl delete`). |
| `items[].trash_path` | string | *(only when `disposition: "trashed"` and the destination is known; additive, schema 1)* Where the item now sits in Trash, so it can be restored. |
| `items[].selected` | boolean | *(selection mode only — a `--selection-file` and/or `--path` was given)* whether this item is in the requested selection. Path-selected items are `selected: true` even when `safe: false` (they are refused at apply, per-item); category-only selection expands to `safe: true` items only, so unsafe items matched by category alone are `selected: false`. Absent when no selection was given. |
| `filters.selection` | object | *(selection mode only)* The effective selection echoed back: `{ "paths": [...], "categories": [...] }` with paths normalized to absolute form. Absent when no selection was given. |
| `errors` | object[] | `{ "path": string, "message": string }` entries for unreadable or failed paths. In selection mode, each refused selected path (unsafe, unknown, or re-check-flipped) also appears here, and the run exits `1`. |
| `excluded_paths` | object[] | `{ "path": string, "reason": string }` entries for mounted/phantom/unknown-device-path exclusions (issue #30): paths the scan refused to walk, count, or consider as candidates (for example `CoreDevice — paired-device mount, not Mac disk, excluded`). Excluded paths never contribute bytes to `summary` totals and never appear in `items`; they are reporting only, not scan errors. |

`items` is sorted by `path` (byte order) so output is deterministic across implementations.

`simulator_clear` (additive, schema 1) is emitted only for `clean --clear-simulators` (see "Full simulator clear" below): `{ "mode": "dry-run"|"apply", "core_simulator_path": string, "before": state, "after": state|null, "commands": [{ "command": string, "argv": string[], "status": "planned"|"not_run"|"completed"|"failed", "exit_code": int|null }], "cleared": boolean }`, where each state is `{ "devices_known": boolean, "device_count": integer, "runtimes_known": boolean, "runtimes": string[], "size_known": boolean, "size_bytes": integer }`. `filters.clear_simulators` is `true` in that mode. When the flag is absent the field is not emitted and scan/clean output is unchanged.

`report_only_summary` (additive, schema 1) is emitted when any report-only/footprint category or `package-manager-purge` is in play. It contains `ios_backups` and `time_machine_snapshots` (existing), plus: `docker_desktop` and `colima` (`{ "item_count", "total_bytes", "path", "report_only": true }`); `simulator` review footprint (`{ "item_count", "device_count", "total_bytes", "path", "report_only_footprint": true }`) when the simulator category is enabled/listed, aggregating device sizes without adding a deletable item; and `package_manager_purge.tools` — one entry per tool (`pnpm`, `corepack`, `bun`, `pip`, `go`, `gh`, `npm`) with `{ "tool", "path", "command", "would_reclaim": "unknown", "would_reclaim_bytes": null, "would_reclaim_known": false, "executed": false, "note" }`. Tool-native purge commands are reported only and are never executed in dry-run or apply mode.

### `doctor`

```json
{
  "schema_version": 1,
  "tool": { "name": "scour", "version": "0.1.0", "implementation": "blood" },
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

Doctor honesty rules: an **empty protected list** (including a missing config file, where defaults protect nothing) makes the `config` check `"warn"` with an explicit WARNING detail — silence would imply protection that does not exist. The `full-disk-access` check is explicitly **shallow** (top-level directory listings only) and its detail must say so; deeper TCC denials can still surface as per-path scan errors. The `simulator` check reports whether `simctl` is available: `"ok"` when it is (simulator discovery is then functional under its opt-in rules), `"warn"` when it is not — in that case simulator devices are still listed with unknown state and are never `safe`, which doctor must say rather than letting the category silently report zero items.

### `analyze`

`scour analyze [--json] [--top <n>] [--depth <n>] [<path>]` emits the largest-paths tree over exactly one target path (default: current directory). It is read-only: it never deletes, moves, or modifies anything, and `--apply` is a usage error. Without `--json` it prints the same tree as indented plain text (name, allocated bytes, file count, depth, path); with `--json`, stdout carries exactly one document:

```json
{
  "schema_version": 1,
  "tool": { "name": "scour", "version": "0.1.0", "implementation": "blood" },
  "command": "analyze",
  "mode": "report",
  "generated_at": "2026-12-11T16:00:00Z",
  "target": "/abs/path",
  "top": 10,
  "depth": 3,
  "filters": { "top": 10, "depth": 3 },
  "summary": { "total_bytes": 40960, "file_count": 9, "node_count": 7, "error_count": 0 },
  "tree": {
    "name": "path", "path": "/abs/path", "bytes": 40960, "file_count": 9,
    "depth": 0, "kind": "directory", "is_symlink": false,
    "children": [], "children_truncated": false, "omitted_children": 0, "omitted_bytes": 0
  },
  "root": "<same node as tree>",
  "errors": []
}
```

| Field | Type | Meaning |
|---|---|---|
| `target` | string | Absolute, normalized target path. Confinement: nothing outside it is read. |
| `top` / `filters.top` | integer | Effective per-level child bound (largest first; ties broken by path byte order for determinism). |
| `depth` / `filters.depth` | integer | Effective depth bound. Nodes at the bound are walker-sized aggregates with empty `children`. |
| `summary.total_bytes` / `summary.file_count` | integer | Allocated bytes / regular-file count of the whole target; always equal `tree.bytes` / `tree.file_count`. |
| `summary.node_count` | integer | Nodes emitted in the (bounded) tree. |
| `summary.error_count` | integer | `errors` length; a non-empty list exits `1` while still emitting the tree. |
| `tree` (alias `root`) | object | Root node. Each node has `name`, `path`, `bytes` (allocated bytes, walker semantics), `file_count`, `depth` (`0` at the target), `kind` (`directory`/`file`/`symlink`/`other`), `is_symlink`, `children`, `children_truncated`, `omitted_children`, `omitted_bytes`. A parent's `bytes`/`file_count` are full subtree totals (computed before truncation), so `children` may sum to less than the parent exactly by `omitted_bytes`. |
| `errors` | object[] | `{ "path": string, "message": string }` for unreadable/un-stat-able entries (fail-closed reporting; the run exits `1`). |
| `excluded_paths` | object[] | `{ "path": string, "reason": string }` for mounted/phantom/unknown-device/CoreDevice paths not walked or counted (zero-byte nodes in the tree when present locally; a target on a foreign mount is refused as an error). |

Size accounting is the walker's — there is no second method: regular files and symlinks contribute allocated blocks, directories contribute only their contents, frontier directories are sized by the walker itself, and hardlinked entries are counted per directory entry exactly as the walker counts them. Symlinks are never followed (a symlink, including the target itself, is a leaf with its own allocated size), directories on a different device than the target are never crossed (reported as zero-byte leaves), and a file target reports a single leaf node. A nonexistent target reports one error and exits `1`.

### `status`

Read-only (`command: "status"`, `schema_version: 1`, no mutation of any kind; `--apply`/`--progress`/`--selection-file`/`--path`/`--category`/`--older-than`/`--root`/`--include-global-caches`/`--fresh-build-days` are usage errors, exit `2`). Only `--json` and `--config` apply. Plain text output carries the same data as the JSON document.

```json
{
  "schema_version": 1,
  "tool": { "name": "scour", "version": "0.1.0", "implementation": "blood" },
  "command": "status",
  "generated_at": "2026-12-17T16:00:00Z",
  "volumes": [
    { "mount": "/", "name": "Macintosh HD", "total_bytes": 494384795648, "free_bytes": 50000000000, "used_bytes": 444384795648, "used_percent": 90 }
  ],
  "memory": {
    "total_bytes": 34359738368, "used_bytes": 20000000000, "free_bytes": 1000000000,
    "active_bytes": 15000000000, "inactive_bytes": 2000000000,
    "wired_bytes": 3000000000, "compressed_bytes": 2000000000,
    "pressure": "normal"
  },
  "cpu": { "load_averages": [1.2, 0.9, 0.8], "logical_cores": 10 },
  "battery": { "percentage": 87, "charging": false, "state": "discharging" },
  "thermal": { "state": "nominal" },
  "top_pressure_sources": {
    "budget_ms": 400,
    "truncated": false,
    "largest": [ { "path": "/Users/willy/Developer/app/.build", "category": "swift-build", "bytes": 1234, "age_days": 40, "safe": true } ],
    "oldest": [ { "path": "/Users/willy/Developer/app/.build", "category": "swift-build", "bytes": 1234, "age_days": 40, "safe": true } ]
  },
  "errors": []
}
```

Field notes:

| Field | Meaning |
|---|---|
| `volumes[]` | Local user-visible volumes (`/` and `/Volumes/*`) with total/free/used allocated bytes and used percent. |
| `memory` | Total physical memory, used (active+wired+compressed), free, active, inactive, wired, compressed, and pressure level from `kern.memorystatus_vm_pressure_level` (`normal`/`warning`/`critical`/`unknown`). |
| `cpu` | Three load averages from `getloadavg` and logical CPU count. |
| `battery` | Present only when a battery is exposed (`pmset -g batt` reports a percentage); omitted (never faked) on desktops. `charging` is boolean; `state` is `charging`/`discharging`/`charged`/`ac-attached`/`unknown`. |
| `thermal` | Present only when `ProcessInfo.thermalState` exposes a state (`nominal`/`fair`/`serious`/`critical`); omitted otherwise, never faked. |
| `top_pressure_sources` | Reuses the scan engine (`collectItems`: existing Discovery + C++ walker) over the configured roots/categories with a short sizing budget (default 400ms; `budget_ms` echoed, `truncated: true` if candidate sizing stopped at the deadline). Lists up to 5 largest (bytes desc) and 5 oldest (age desc) non-contained items found so far. It is never a mutation and never acts on the results. |
| `errors[]` | Same shape as scan/clean errors. Exit `0` when empty, `1` if partial errors occurred. |

`status` targets a **<1s** readout; its top-pressure-source scan is bounded (no multi-second full crawl), contains no daemon/background polling/notifications, and never invokes sudo.

## Progress stream (`--progress`, schema_version 1)

With `--progress`, `scan` and `clean` emit one NDJSON object per line on **stderr**; stdout is never touched by the stream (with `--json`, stdout remains the single final JSON document above, so existing consumers keep working). Without `--progress` there is zero event output.

Every event carries the envelope `{ "schema_version": 1, "event": ..., "command": ..., "mode": ..., "phase": ..., "items_scanned": ..., "bytes_found": ..., "current_path": ..., "percent": ... }`:

| Field | Meaning |
|---|---|
| `event` | `"progress"` (periodic), `"error"` (a per-path error, also present in final `errors[]`), `"done"` (terminal for `scan` and dry-run `clean`), `"clean_completed"` (terminal for `clean --apply`), or a deletion event (below). |
| `command` / `mode` | As in the final JSON (`scan`/`clean`; `report`/`dry-run`/`apply`). |
| `phase` | `"discover"` (candidate enumeration), `"size"` (walking/sizing candidates), `"git-check"` (git safety evaluation), `"delete"` (apply-mode deletion), `"done"` (terminal). |
| `items_scanned` | Candidates whose sizing/evaluation has completed. Monotonic non-decreasing across the stream. |
| `bytes_found` | Sum of `bytes` over **non-contained** candidates completed so far. Monotonic non-decreasing; on the terminal event it equals `summary.total_bytes`. Contained candidates are walked but not added (their bytes are already their ancestor's). |
| `current_path` | Coarse location only: a scan root, a category root / candidate parent, or the item being deleted — never per-file spam. `null` when not applicable. |
| `percent` | `items_scanned`-based completion during discover/size (denominator = discovered candidates) or processed/total during delete, as a number `0`–`100`. `null` when no real denominator exists yet (e.g. early discovery) — never fabricated. Terminal events report `100`. |

Emission is throttled (minimum interval and/or minimum items/files between emits, including inside the C++ walker) so backpressure cannot measurably slow a scan; counters are cumulative snapshots, so dropped intermediate emits lose nothing.

The terminal event (`done` / `clean_completed`, `phase: "done"`) additionally carries `item_count`, `total_bytes`, `reclaimable_bytes`, `skipped_bytes`, `freed_bytes`, and `trashed_bytes`, which **must equal** the final JSON `summary` fields of the same names. For `clean --apply` it also carries `deleted_count` (items removed from their origin, any disposition) and `trashed_count`. Mid-run errors appear both as `"error"` events (`path`, `message`) and in the final JSON `errors[]`; exit code `1` (partial) is preserved.

Deletion events (apply mode, `--progress` only; phases all `"delete"`):

| Event | Extra fields |
|---|---|
| `item_delete_started` | `path`, `category`, `bytes`, `verdict: "deleting"` |
| `item_deleted` | `path`, `category`, `bytes`, `bytes_freed` (the item's bytes, credited once; `0` only for a contained item deleted through its ancestor, whose bytes are counted through the ancestor), `verdict: "deleted"` — permanently removed items (including `git worktree remove` and `simctl delete`) |
| `item_trashed` | `path`, `category`, `bytes`, `bytes_freed: 0`, `bytes_trashed` (credited once, `0` for a contained item trashed through its ancestor), `trash_path` (when known), `verdict: "trashed"` — the item is recoverable in Trash and **no space was freed** |
| `item_delete_failed` | `path`, `category`, `bytes`, `bytes_freed: 0`, `verdict: "failed"`, `reason` |
| `item_skipped_unsafe` | `path`, `category` (or `null` for an undiscovered path), `bytes`, `bytes_freed: 0`, `verdict: "skipped_unsafe"`, `reason` — emitted for refused selections (unsafe/protected/symlink/outside-scope at discovery, unknown paths, and deletion-time re-check flips). In legacy no-selection apply, only re-check flips emit this; items never attempted because unsafe at scan do not. |

These events are the audit trail: summing `bytes_freed` over `item_deleted` events equals `summary.freed_bytes`, summing `bytes_trashed` over `item_trashed` events equals `summary.trashed_bytes`, and the terminal `clean_completed` event carries both directly. Tool-mediated deletions (e.g. `git worktree remove`) emit `item_deleted`, never `item_trashed`. The human-readable summary follows the same accounting: it prints `… freed` and, when anything was trashed, `… trashed (recoverable; not freed until Trash is emptied)`. All of this is additive over schema 1: `schema_version` stays `1`, existing field meanings are unchanged except that `freed_bytes` now honestly excludes trashed bytes it would previously have claimed (previously every removal was permanent, so no historical document is reinterpreted).

## Selection (`--selection-file` / `--path`)

`clean` can be driven non-interactively with an explicit selection. A selection file is JSON:

```json
{ "schema_version": 1, "paths": ["/abs/path/to/item"], "categories": ["swift-build"] }
```

`paths` and `categories` are each optional, but at least one key must be present; `schema_version` must be `1`. `--path` values merge into `paths`. Malformed input — unreadable file, invalid JSON, wrong/missing `schema_version`, non-string paths, unknown category ids, neither key present — exits `2` and deletes nothing (validation happens before any discovery or deletion).

Semantics (all existing guards apply unchanged — protected paths, git guards per invariant 3 (full repo-wide guard for whole-checkout categories, narrow path-scoped guard otherwise), symlink, outside-scope, age fail-closed, containment family rule, deletion-time re-check; invariants 2, 3, 6, 7, 8, 9):

- The engine re-discovers candidates and evaluates verdicts from scratch, then intersects the selection with the current state. A stale selection can never widen what is deletable.
- **Path selection** selects exactly the named item (normalized absolute path equality), whatever its verdict. A path-selected item that is unsafe/protected/symlinked/out-of-scope is refused: never deleted, reported per-item (`item_skipped_unsafe` + `errors[]` + `selected: true, safe: false` in JSON), exit `1`. A path-selected path that was not discovered as a candidate (nonexistent, outside scope, a top-level directory, a markerless lookalike, …) is likewise refused per-item and never deleted.
- **Category selection** expands to items in those categories that are *currently* `safe: true` only. Unsafe items in a selected category are simply not selected (no refusal, no error) — selecting a category can never pull in an unsafe item.
- `clean` with a selection but without `--apply` is a dry-run preview of exactly that selection: `mode: "dry-run"`, nothing deleted, `selected` flags show the intended set (`selected: true` + `safe: true`). The preview set equals the set a subsequent `--apply` with the same selection and unchanged state would intend.
- `clean --apply` with a selection deletes only selected items that still pass every guard at deletion time (invariant 7 re-check per item, including its whole containment family). Safe items **not** in the selection are untouched. A selected contained item goes with its selected ancestor; a selected contained item whose ancestor is not deleted is judged (and re-checked) on its own merits within the family rule. A contained item whose family is unsafe (e.g. a `.build` inside a too-recent scratch clone) is therefore refused however it was selected — by explicit path it is reported per-item (`selected: true`, `safe: false`, reason naming the blocking relative); by category alone it is never selected. There is no way to carve a nested item out of a subtree the same scan calls unsafe.
- `clean --apply` **without** a selection keeps the original CLI behavior exactly (all safe items).
- Exit codes: `2` malformed selection; `1` if any path-selected item was refused/failed/skipped (details in `errors[]` and events); otherwise as before (`0`, or `1` for unrelated walk/delete errors). Dry-run previews with refused selections still emit the full JSON document (with `errors[]`), so a UI can render the locked/refused rows.

## Full simulator clear (`clean --clear-simulators`, issue #61)

`--clear-simulators` is a dedicated, explicit `clean` mode for the deliberate full simulator wipe before an Xcode / Command Line Tools update. It is **not** a category, threshold, config setting, or default behavior, and no config key (such as `clear_simulators` or a `[clear_simulators]` section) can enable it. Without the flag, behavior is exactly as before: CoreSimulator stays protected/excluded from default scans and selections, and the selective v1.1 `simulator` category keeps its own guards.

When the flag is present:

- **Dry run (no `--apply`)**: read-only `simctl list devices --json` / `simctl list runtimes --json` and a no-symlink walk of `~/Library/Developer/CoreSimulator` produce before device count, runtime list, and CoreSimulator allocated size. All four commands are reported `planned`; zero mutating `simctl` commands run and nothing is deleted.
- **Apply (`--apply`)**: run exactly these commands through `simctl`, in this order, stopping at the first non-zero exit or timeout: `simctl shutdown all`, `simctl delete all`, `simctl delete unavailable`, `simctl runtime delete all`. The output records per-command `status`/`exit_code`, before/after device count, runtimes, and CoreSimulator size, and `cleared: true` only when all four completed. A failed command is reported and the remaining commands stay `not_run`; exit code is `1`. Scour never falls back to filesystem deletion of CoreSimulator or device directories.
- **Fail closed**: if the initial `simctl` inspection fails or is malformed, nothing is executed, an error is recorded, and exit code is `1`. An unreadable CoreSimulator size is reported with `size_known: false` and surfaces as an error.
- **Output**: JSON is a schema_version 1 `clean` document with empty `items`/zero `summary`, `filters.clear_simulators: true`, and the additive `simulator_clear` object above (the machine-readable audit record of before/after state and commands). Human output prints the same before/after device counts, runtime lists, size, command statuses, and result.
- **Selection/scoping**: the mode is self-contained — `--selection-file`, `--path`, `--category`, `--older-than`, `--root`, `--include-global-caches`, `--fresh-build-days`, `--permanent`, and `--progress` are usage errors (exit `2`) when combined with it. Only `--json`, `--apply`, and `--config` are accepted.
- No scheduled or automatic path passes this flag.

## Target categories

### 1. Build artifacts

- Xcode `DerivedData`
- `.xcresult` bundles
- SwiftPM `.build`
- Rust `target/`
- JS `node_modules` and `.next`

These are regenerated by the next build, so the main risks are deleting something currently in use or something under a protected path. Each candidate (in every destructive category, not only build artifacts) is also checked against the containing git repository with a **narrow, path-scoped guard**: the candidate is `safe: false` only if git proves there are tracked files at or below the candidate path itself (`git-tracked files inside — not disposable`, via `git ls-files`) or non-ignored untracked/modified entries at or below it (`non-ignored untracked or modified files inside — not disposable`, via path-scoped `git status --porcelain -- <path>` against the nearest enclosing repo). Gitignored build output never blocks, and repo-wide state outside the candidate (uncommitted changes elsewhere, untracked files elsewhere, stashes, unpushed commits, no remote) does not block it either — deleting gitignored build output cannot lose work. The checks run at scan time and fresh at deletion time, and fail closed if git is unavailable or any query errors/times out. Paths clearly outside any git repo incur no git cost. Only whole-repo `scratch-clone`/`git-worktree` candidates get the full strict guard below (their own tracked checkout is the item); a parent repo tracking that path as a gitlink still refuses.

### 2. Git and agent hygiene

- Stale git worktrees (registered in another repo's `.git/worktrees`, older than *N* days).
- Clean scratch clones older than *N* days (for example `~/Developer/t3-runs`).

**Strict guard (this group only):** the full repo-wide guard below applies *only* to `git-worktree` and `scratch-clone` — the categories that delete a whole checkout. Every other category uses the narrow path-scoped guard described in group 1. An item in this group is only `safe` if **all** of the following hold:

1. `git status --porcelain` (including untracked files) is empty.
2. There are no unpushed commits (no commits reachable from local branches that are not on any remote-tracking branch; a repo with no remote is treated as unpushed).
3. No stash entries exist.
4. For worktrees, the same checks run inside the worktree.
5. The item is older than the age threshold.

If any git command fails or times out, the item is `safe: false`. Removal of stale worktrees goes through `git worktree remove` (or an equivalent that also prunes the administrative entry) rather than a raw delete, so the parent repo's worktree list stays consistent. For the same reason worktrees are **never trashed**, even though `clean --apply` trashes other categories by default: moving a worktree directory to Trash would not unregister it, leaving the parent repo pointing at a path in Trash. Undo for a removed clean worktree is `git worktree add` (its commits were required to be pushed/clean before it was ever `safe`).

### 3. Package and tool caches

- Homebrew cache
- Cargo registry and git caches
- `pnpm` store and `npm` cache
- `uv` and `pip` caches

Where the tool offers its own cleanup command (`brew cleanup`, `pnpm store prune`, `uv cache prune`), scour may call it instead of deleting files directly, and reports the freed bytes.

**pnpm store exception (normative):** the store is *prune-only*. It is never `safe` and never wholesale-deleted (`rm` of the store breaks integrity for every pnpm project). Scans report the store's size with `prune_only: true` and a reason prescribing `pnpm store prune`; its reclaimable bytes are whatever prune frees — prune-bounded and not knowable from the store size alone — so they are never counted in `reclaimable_bytes`. scour reports and prescribes; it does not invoke `pnpm store prune` itself (freed bytes would require parsing tool output).

### 4. v1.1: simulators, DeviceSupport, package and Library caches/logs

All categories in this section are double opt-in (see the category table) and inherit every safety invariant above. Only the enumerated locations are ever considered; nothing else under `$HOME` is discovered by these categories.

**Simulator and XCTest devices (`simulator`, `xctest-device`).** Items are direct children of the enumerated devices bases whose names are UDID-shaped (`8-4-4-4-12` hex); the bases themselves and non-UDID children are never items. State comes from `xcrun simctl list devices --json` (parsed JSON, never scraped text; a missing, failing, timed-out, or malformed simctl response leaves every device's state unknown and therefore unsafe), corroborated by each device's `device.plist` (`lastUsedAt`, runtime, name) for evidence only — the plist alone never establishes known state. A device is `safe` only when **all** hold, and each failure is `safe: false` with the evidence in `reason` and `items[].simulator`:

1. simctl reports the UDID with state exactly `Shutdown`. Unknown, missing, unparseable, `Booted`, or any other state refuses (fail-closed).
2. The device's runtime has no booted device in the same simctl listing (extra scrutiny for runtimes in use). Runtimes themselves are never items and never deleted in v1.1.
3. Recency: both the newest-mtime age (`age_days`) and the last-used age (`simctl`/`device.plist` `lastUsedAt`) are at least the effective threshold — the stricter of the category default (`simulator_days`/`xctest_device_days`, default 7) and any explicit `--older-than`. An explicit `--older-than 0` therefore cannot make a recent device safe.

Deletion goes through `simctl delete <UDID>`, never raw file removal, and the deletion-time re-check re-queries simctl, so a device booted since the scan is refused. **Do not sum `CoreDevice/DeviceFS` virtual mounted sizes as real disk usage** — sizes are allocated bytes from the standard walker, never virtual mount sizes.

On systems where `xcodebuild test` clones live directly under `CoreSimulator/Devices` (current Xcode), those devices are covered by the `simulator` category; `xctest-device` enumerates the dedicated XCTestDevices bases where present.

**DeviceSupport (`device-support`).** Items are direct children of `~/Library/Developer/Xcode/iOS DeviceSupport`. The version is the first dotted-numeric token in the directory name (`27.2.1` in `iPad13,1 27.2.1 (24B156)`). The newest parseable version among current siblings is presumed current and is **never** safe; unparseable names and an undeterminable newest version fail closed. Older versions are safe only past `device_support_days` (default 30) and all inherited guards; the newest version is re-read at deletion time.

**Package caches (`gradle-cache`, `maven-cache`, `bun-cache`).** Whole enumerated cache directories (`~/.gradle/caches`, `~/.m2/repository`, `~/.bun/install/cache`), regenerated on demand, under the inherited guards. Existing categories (`homebrew-cache`, `cargo-cache`, `npm-cache` for `~/.npm/_cacache`, `python-cache`) are unchanged; `pnpm-store` remains prune-only.

**Library caches (`library-caches`).** Direct children of `~/Library/Caches` except `Homebrew` and `pip` (owned by their dedicated categories). An item is safe only past `library_caches_days` (default 14) **and** when its app does not appear to be running (process table via `ps -axo pid=,ppid=,command=`). Scour's own PID and ancestor chain (up to launchd) are excluded so its launcher/shell command line can never self-match. Known bundle ids / cache directory names map to their enumerated owning process names/argv tokens (e.g. `com.apple.DeveloperTools` and `com.apple.dt.Xcode` refuse while `Xcode`, `xcodebuild`, `XCBBuildService`, `SourceKitService`, or `swift-frontend` is running; `JetBrains` refuses while a JetBrains IDE runs; `com.docker.docker` refuses while Docker Desktop/daemon processes run), matched boundary-aware over the process command line. Unknown names match process identity only, not arbitrary argv arguments: executable basename, a `.app` bundle name the executable lives in, or a recognized interpreter's exact script basename/stem (e.g. `python3 deno`). Filenames/paths passed as arguments (shell `-c` strings, editors opening `~/Library/Caches/deno/foo`, `grep deno`, `open /Applications/Deno.app`) do not count. Executable scripts invoked by unrecognized wrappers/interpreters or with different script names are a documented residual (not covered). If the running-app check cannot be performed, items fail closed. The check re-runs at deletion time using the same mapping and PID/ancestor exclusion.

**Library logs (`library-logs`).** Direct children of `~/Library/Logs` — directories and top-level regular files (not special files; symlinks are refused, never followed) — safe only past `library_logs_days` (default 30) and all inherited guards.

**Mole-parity categories (epic #70).** `app-support-caches`, `dev-app-caches`, `dev-app-logs`, `apple-caches`, and `package-manager-purge` are double opt-in and enumerated only from the explicit locations in the category table; each has its own `[age]` threshold. Every candidate inherits all generic guards (protected/config-refused, symlink, mount, git-tracked, unknown/too-recent age, deletion-time re-check). Running-app refusal uses the same process-table mapping as `library-caches` against the candidate's enumerated owner (Slack, Discord/other Electron apps, Cursor, JetBrains/Toolbox, Zed, OpenCode, Chrome/Chromium for Playwright MCP, Apple helpd/GeoServices/CrashReporter, Bundler/gem/npm); an unreadable process table or unmapped enumerated path fails closed. `apple-caches` lists `/Library/Logs/CrashReporter` items but refuses them `safe: false` because scour never uses sudo. `package-manager-purge` reports tool-native would-reclaim entries (unknown unless the tool itself can report a size; never guessed), never invokes a purge command in dry-run, and never runs sudo.

**Browser cleanup extension (#67).** Extends `browser-cache` with GoogleUpdater `crx_cache` (directory item) and its two `.old` files, Chrome `Crashpad/completed/*.dmp` reports, and non-current Chrome framework version directories under the installed app's `Versions/`. Current/active version is read from `Versions/Current`; if it cannot be determined, the app bundle is a symlink, the Versions directory is not writable, or the candidate is the current version, the item is refused `safe: false`. Chrome/GoogleUpdater running refuses the corresponding items (fail-closed process mapping, re-checked at delete time).

**Report-only footprint categories (`docker-desktop`, `colima`, simulator review).** `docker-desktop` (`~/Library/Containers/com.docker.docker/Data`) and `colima` (`~/.colima/_lima`) are default global categories with `category_is_report_only` semantics: listed with path + allocated byte size, always `safe: false`, never selected/deleted even with `--apply` or explicit path selection, and no config flag can make them deletable. Deletion is a separate future decision and no sudo is used. The existing opt-in `simulator` category's guarded device cleanup is unchanged; its dry-run JSON/human output also gains a report-only aggregate footprint summary (`report_only_summary.simulator`) with device count and total bytes, never auto-cleaning anything in the default scan.

**Testing seams (informational).** `$SCOUR_SIMCTL` (simctl-compatible executable, invoked without the `simctl` prefix; default `/usr/bin/xcrun simctl`), `$SCOUR_PS` (default `/bin/ps`; fixture rows may be `pid ppid command` or legacy command-only lines), `$SCOUR_CHROME_APP` (fixture-only Chrome app bundle path; fixture HOME directories isolate from the host's real `/Applications`), and the other `SCOUR_*` fixture overrides let contract tests drive fixtures without touching real devices or processes, mirroring the existing `$HOME` seam. They are compiled in only when the binary is built with `-Xswiftc -DSCOUR_TEST_SEAMS`; production release builds ignore them, so an inherited environment variable cannot disable a safety check. They do not change any verdict rule. Mount-guard seams (issue #30) `$SCOUR_FAKE_DEVICE_OVERRIDES` and `$SCOUR_FAKE_DEVICE_RECHECK_OVERRIDES` (`;`-separated `prefix=devid` or `prefix=unknown` entries; the second applies only during deletion-time re-checks) simulate device-id changes without real mounts and are likewise ignored by production builds. `$SCOUR_GIT` (fixture-only) substitutes a git wrapper executable so tests can simulate a git failure on `ls-files` or a tracked-state flip between scan and deletion; production builds ignore it.

**Not in v1.1:** simulator runtime listing/deletion inside the v1.1 category, bulk `simctl delete unavailable` inside the v1.1 category (the separate explicit `clean --clear-simulators` mode above is the only path that runs those simctl commands), a dedicated preview-clone category (clones under `Devices` are covered as `simulator` devices), Docker/Colima deletion or pruning (report-only only, #69), app-uninstall leftovers/orphan preferences, and system optimizers. The app uninstaller and Mole's app-removal flow remain explicitly out of scope; browser caches/Trash/installers are specified by issue #5 above.

## Hard safety invariants

1. **Dry run by default.** `scour clean` never deletes anything unless `--apply` is passed.
2. **Protected paths.** Paths listed in config are never deleted, and neither is anything inside them. A candidate that *contains* a protected path is also skipped.
3. **Never delete dirty or unpushed git state — scoped to what is being deleted.** A whole-checkout item (`git-worktree`/`scratch-clone`) whose repository has uncommitted changes, untracked files, stashes, or unpushed commits (including no remote) is `safe: false`. For every other item inside a repository, the guard is path-scoped to the item itself: tracked files or non-ignored untracked/modified entries at or below the item make it `safe: false` (see invariant 10), while gitignored contents and repo-wide dirt outside the item do not block it. Any git error/timeout fails closed.
4. **Never follow symlinks when deleting.** Symlinks are unlinked, never traversed. A symlink that points into a protected path does not make the target deletable, and a symlinked candidate itself is never followed.
5. **Never cross mount points or APFS firmlinks blindly (issue #30).** Scans stay on the starting filesystem (`du -x` semantics): entries are excluded when their `st_dev` differs from the scan root's device or when device identity cannot be determined (fail closed — do not descend, do not count, never a candidate). A scan root or analyze target on a foreign mounted filesystem is refused by default with a clear error (there is no opt-in flag). Excluded paths are reported in `excluded_paths` and human output with a plain-language reason and never contribute to byte totals. `~/Library/Developer/CoreDevice` (including `DeviceFS`, a paired-device mount) is explicitly protected belt-and-suspenders: never a candidate or deletion target in any mode even if mount detection fails, and DeviceFS is never walked. Device identity is re-probed at deletion time; a device change or unknown identity refuses the deletion. The device guard applies in the walker, discovery, sizing, analyze, and optimize tasks.
6. **Never operate outside the named scope.** By default discovery is confined to the named roots (root scope) and `--apply` refuses to delete anything outside them. Global-scope candidates (known cache/DerivedData locations, out-of-root worktrees/scratch dirs) are discovered and deletable only with the explicit opt-in (`--include-global-caches` or `include_global_caches = true`), and even then only at known global locations; the deletion-time re-check enforces the same confinement. `/`, `~`, `~/Developer`, and similar top-level directories can never be items themselves.
7. **Re-check at deletion time.** In `apply` mode, safety guards are re-evaluated immediately before each deletion, in case state changed since the scan.
8. **Fail closed.** Any error while checking safety marks the item `safe: false`. In particular, a zero/missing newest modification time means the age is *unknown* (`age_days: -1`): unknown age never passes an age gate, is excluded by any explicit `--older-than > 0`, and is unsafe under every category default.
9. **Nested items share one verdict (containment family rule, #14).** Items joined by `contained_by` (an ancestor candidate and everything nested in it) are counted as one item in the summary, so they are also judged as one: the family is `safe` only if *every* member is safe on its own merits. An item blocked only by this rule says so in its `reason`, naming the unsafe relative. This applies identically to scan verdicts, category/path selection, legacy (no-selection) apply, and the deletion-time re-check (which re-evaluates the whole family). Rationale: an ancestor's unsafety (too recent, dirty, protected, …) is a judgment about its whole subtree — reporting a nested item as independently deletable would contradict both that judgment and the summary, which counts the subtree's bytes once, through the ancestor. The rule relates candidates listed in the same scan; an item whose containing candidate is not listed (its category not enabled, or it was filtered out) is judged standalone by its own guards (which include the enclosing repo's git state and protected-path containment regardless).
10. **Never delete git-tracked paths (Dec 20 incident).** A candidate that is git-tracked or contains tracked files in its containing repo (or in any parent enclosing repo's index, e.g. a gitlink) is `safe: false` with reason `git-tracked files inside — not disposable`; a candidate (other than a whole-checkout candidate, which invariant 3's full guard covers) containing non-ignored untracked or modified entries at/below itself in its nearest enclosing repo is likewise `safe: false` (`non-ignored untracked or modified files inside — not disposable`, via path-scoped `git status --porcelain`). The guard is centralized for every destructive category (build artifacts, caches/logs, orphan leftovers, installers, etc.), uses a path-scoped index query (`git ls-files -z -- :(icase,literal)<path>`) cached per (repo, path), catches staged additions, partially tracked directories, and tracked files deleted in the worktree but still in the index/HEAD, handles nested repos/submodules and linked worktrees (`.git` file), and fails closed if git is unavailable or the query fails/times out. Paths clearly outside any git repo incur no git cost. Report-only categories and the prune-only pnpm store remain never-deletable regardless; the guard is re-queried fresh at deletion time.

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
# v1.1 opt-in category recency floors (simulator/device recency is the
# stricter of these and any explicit --older-than; never weakened below)
simulator_days = 7
xctest_device_days = 7
device_support_days = 30
library_caches_days = 14
library_logs_days = 30
# Mole-parity categories (epic #70)
app_support_caches_days = 14
dev_app_caches_days = 14
dev_app_logs_days = 30
apple_caches_days = 14
package_manager_purge_days = 14
docker_desktop_days = 14
colima_days = 14
# Browser-cache age threshold (default 0 = no age refusal; e.g. 14 opts in)
browser_cache_days = 0

[categories]
# Disable categories by id
disabled = []
```

A missing config file is fine; defaults apply. An invalid config file is an error (exit `2`). Categories listed under `[categories] disabled` are never discovered, including when named explicitly with `--category`.

## Optimize tasks (issue #7)

Named, one-at-a-time maintenance tasks (Mole `optimize` parity). There is **no "optimize all"** in v1: `scour optimize` with no task prints task help and exits `0`; more than one task, an unknown task, or `all` exits `2`. Scan/clean-only flags are usage errors on optimize. `--json`, `--apply`, and `--config` are supported.

| Task | Behavior | Notes |
|---|---|---|
| `flush-dns` | Report-only | Requires privilege; reports `manual_command` (`dscacheutil`/`mDNSResponder`) and never runs it. |
| `rebuild-launch-services` | Report-only | System-managed Launch Services database; reports the `lsregister` command and never runs it. |
| `clear-font-caches` | User cache removal (`--apply`) | Fixed targets `$HOME/Library/Caches/com.apple.FontRegistry` and `$HOME/Library/Caches/com.apple.ATS`. |
| `reset-quicklook-cache` | User cache removal (`--apply`) | Fixed target `$HOME/Library/Caches/com.apple.QuickLook.thumbnailcache`. |
| `clear-icon-cache` | User cache removal (`--apply`) | Fixed target `$HOME/Library/Caches/com.apple.iconservices.store`. |

Shared safety model for every task: dry run by default (`mode: "dry-run"`); only `--apply` may mutate, and report-only tasks still mutate nothing under `--apply`; no sudo is ever invoked (privileged/system-managed work is reported as `manual_command`, never executed); targets are fixed enumerated user cache paths under `$HOME/Library/Caches` (never user-supplied paths, never system locations, never outside the fixed cache root); config `protected` paths are honored for the target, anything inside it, or an ancestor; symlinks — the target itself, any path ancestor, or entries inside a tree — are never followed/traversed (internal symlinks are unlinked only); mount crossings and running-process conflicts (a process holding a file inside the target open) refuse fail-closed; every guard is re-checked immediately before deletion; a task that needs privilege reports the command and exits without mutating. Running `scour optimize` is a separate command from scan/clean: scan/clean contracts and behavior are unchanged. Explicitly excluded and never offered as tasks: Spotlight index rebuild and inactive-memory purge.

`optimize --json` emits a `schema_version: 1` document with `command: "optimize"`, `task`, `mode`, `generated_at`, task docs (`description`, `useful_when`, `risk`), `requires_privilege`, `report_only`, `manual_command` (string or `null`), `targets` (sorted by path; each `{path, action, safe, reason, exists, bytes, file_count, deleted}` where `action` is `absent|would_remove|removed|skipped|failed`), `summary` (`target_count`, `total_bytes` over would_remove/removed targets, `freed_bytes` over deleted targets), and `errors` (`{path, message}`). Exit `0` on success/report-only/skips, `1` on per-path errors/delete failures, `2` on usage/config errors. Contract proof lives in `bench/contract-tests-07-optimize` and runs on fixtures only.

## Menu bar app (v1.2, informational)

The macOS menu bar app (`apps/scour-menubar/`) is a consumer of this contract, not a second implementation. It drives the engine only as a subprocess (`scan`/`clean` with `--json --progress`, `doctor --json`, explicit `--selection-file` for cleans), verifies `schema_version: 1` plus the `--progress`/`--selection-file` capabilities before enabling actions, and contains no verdict or deletion logic of its own. Its doctor-attention mapping (presentation only, no change to doctor semantics): `config` warn/fail (notably the empty-protected-list warning), `full-disk-access` warn/fail, `git` fail, and `disk-free` warn/fail drive the attention state; the `simulator` (simctl availability) and `category-locations` checks are shown in a details list but never drive attention. Audit entries derived from deletion events are stored app-locally (JSONL under `~/Library/Application Support/ScourMenuBar/`). The normative contract remains everything above; v2 implementations must satisfy the engine sections exactly as before.
