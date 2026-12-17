# Adding a category (the extension seam)

This is the checklist a new category (e.g. the v1.1+ slices in issues #4–#10) must follow so it inherits **all** of scour's safety machinery instead of reimplementing — or accidentally bypassing — any of it. The normative contract remains [SPEC.md](SPEC.md); this file only names the touch points in the v1 (`implementations/swift-cpp`) code.

## Touch points (engine)

1. **Declare the id** in `Category` (`Discovery.swift`): add the `CaseIterable` case with its raw id, append it to `defaultOrder` if it is on by default (or leave it out for opt-in categories like `simulator`), set `isGlobalCategory` (true iff the items live at known `$HOME` locations rather than under a named root), and give it a `displayReason`.
2. **Discovery** adds candidates only through `Discovery.add(path:category:)` — either in `scanRoot` (project-local artifacts under the named roots; a marker file is required, so a lookalike directory is never mistaken for the artifact) or in a known-location scan (`scanKnownItem` / `scanKnownChildren`) wired into `collectItems` in `main.swift`. Global-scope locations must be discovered **only** under the existing global opt-in (`--include-global-caches` / config / root-covers-`$HOME`), exactly like the current caches; listing the category with `--category` never implies the opt-in. Enumerated locations only — never "search the disk" for a pattern.
3. **Age policy** is one `ageThreshold(for:…)` case in `main.swift`. Explicit `--older-than` overrides every category default; unknown age (`age_days: -1`) fails closed for free.
4. **Safety is inherited, not written.** `SafetyEvaluator.evaluate` already applies, to every candidate of every category: symlink refusal, top-level refusal, protected-path containment (both directions), scope confinement, the enclosing-repo git guard (dirty / untracked / stash / unpushed / no-remote), unknown-age fail-closed, and the category age gate. A new category adds *no* per-category safety code unless it is genuinely special (see "Special categories" below), and must never add a path that deletes outside `deleteItem`.
5. **Deletion** goes through `deleteItem` (`main.swift`), which re-checks every guard at deletion time (invariant 7) and emits the same progress/audit events for every category. Tool-mediated cleanup (like `git worktree remove`) belongs inside `deleteItem` behind the same re-check, nowhere else.

## Inherited for free (do not reimplement)

- Dry-run default; nothing deletes without `--apply`.
- Root/global scope confinement at scan and at deletion time.
- Selection (`--selection-file` / `--path`): category ids validate against `Category`, path selection is exact-match against discovered candidates, category expansion selects `safe: true` only.
- Containment (#14): if a new category's items can contain — or be contained in — another candidate, `markContained` + the family rule apply automatically. Think about this when picking the age threshold: an ancestor category and a nestable child category form one family verdict, so a child that can be *independently* unsafe (fresh, unknown-age, symlinked) will block its ancestor, and vice versa. That is intended.
- Progress stream, JSON schema, summary accounting, menu bar rendering (the app contains no category or safety logic; it renders engine verdicts).

## Special categories

- **Prune-only** (the tool owns the store's integrity): follow `pnpm-store` — report size with `prune_only: true`, always `safe: false`, reason prescribing the tool's own prune command, never counted as reclaimable. The check lives in `SafetyEvaluator.evaluate` beside the pnpm case.
- **Opt-in / dangerous categories** (running-app data, Trash, system mutations): stay out of `defaultOrder`, require explicit `--category`, and refuse on conflicts (e.g. the owning app is running) as a `safe: false` verdict reason — never as a prompt or a best-effort delete.

## Tests (required with the category)

- Fixtures in `bench/generate-fixtures` (fake `$HOME` only): one safe instance, plus the unsafe variants that matter for the category (too recent, markerless lookalike absent, protected, dirty/unpushed repo where relevant, symlink).
- Contract checks in `bench/contract-tests` for those verdicts, and — if the category can nest inside or around another candidate — the family cases (safe-in-unsafe, unsafe-in-safe, safe-in-safe).
- The `doctor` honesty rule: until discovery actually ships, a recognized-but-unimplemented category warns in `doctor` instead of silently reporting zero items.
