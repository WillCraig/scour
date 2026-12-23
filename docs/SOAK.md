# Overnight soak note

## Read-only real-tree soak (2026-12-22 22:21 ET → 2026-12-23 06:21 ET, issue #56)

**Purpose:** exercise the production Blood engine read-only against the real
`~/Developer` tree over a multi-hour period and look for errors, nondeterminism,
pathological runtime/memory behavior, or safety surprises. This is one
overnight step toward #56's multi-day daily-driver gate; **the issue stays open**.

**Method (no real-path `--apply` was ever run):**

- Binary: release production build of `implementations/blood` (`scour 0.1.0`,
  implementation `blood`, Blood 0.0.19, 1,413,323 bytes). No fixture seams.
- Config: `~/.config/scour/config.toml` (31 protected paths).
- Root: `~/Developer`; the loop ran every 10 minutes for 8 h (47 cycles,
  297 total engine invocations), each with `/usr/bin/time -l`:
  - `scour scan --json --root ~/Developer --config …` (twice back-to-back for
    a normalized item-list determinism check: path, category, bytes, safe,
    reason)
  - `scour clean --json --root ~/Developer --config …` (**dry run only** —
    never `--apply`, never `--permanent`, never `--selection-file`)
  - `scour doctor --json --config …`
  - `scour status --json --config …`
  - `scour analyze --json --top 5 --depth 2 --config … ~/Developer`
- Every third cycle additionally ran
  `scour scan --json --root ~/Developer --include-global-caches --config …`
  (15 runs, still read-only report mode).
- A separate quiet-window benchmark job is recorded in `docs/BENCHMARKS.md`.

### Aggregate results

| Run | Invocations | Exit status | Notes |
|---|---|---|---|
| `scan` (confined) | 47 | `0` every time | 0 errors; 30–34 items as live projects changed; total bytes 4.97–5.96 GiB; reclaimable **4.13 GiB constant** across all 47 cycles |
| `scan` repeat | 47 | `0` every time | normalized item tuple lists matched in **46/47** back-to-back pairs; the single difference was one `.build` item present in the second scan but not the first, consistent with a live tree change rather than ordering/nondeterminism |
| `clean` preview | 47 | `0` every time | `mode: dry-run` in all 47; `freed_bytes` and `trashed_bytes` 0 in all 47 (nothing mutated) |
| `scan --include-global-caches` | 15 | `1` every time (partial errors) | 0 unexpected errors: exactly the same 3 unreadable Library paths every run (macOS TCC privacy denials: MobileSync backup dir, two Safari cache dirs), reported in `errors[]`; 98–106 items; total 13.81–20.37 GiB; reclaimable ~6.68 GiB; fully reported JSON each run |
| `doctor` | 47 | `0` every time | only warning is `ios-backup` (present but unreadable — same TCC denial); config/git/FDA/disk-free/simulator/category-locations/time-machine-snapshot all `ok` |
| `status` | 47 | `0` every time | 3 volumes; thermal `nominal` every run; no errors |
| `analyze` | 47 | `0` every time | 0 errors; 1.37–5.03 s |

**Performance / memory (under heavy concurrent machine load for most of the
window, 1-minute load average peaking in the hundreds during other agents):**

- Confined `scan`: elapsed min/median/max **3.20 / 5.11 / 34.78 s**; peak RSS
  min/median/max **11.0 / 12.3 / 12.5 MiB**.
- `clean` dry-run: elapsed 2.43–9.46 s; peak RSS 11.9–12.8 MiB.
- Global `scan`: elapsed 6.87–17.57 s; peak RSS 17.3–18.9 MiB.
- `doctor`: peak RSS ≤ 7.8 MiB; `analyze`: peak RSS ≤ 13.3 MiB.

**Notable verdicts:** reclaimable total (4,436,549,632 B) stayed stable while
the visible item count drifted 30→34 as new project `.build` directories
appeared on the live tree; no crashes, hangs, JSON parse failures, growing-RSS
trend, or safety regression were observed. The 15 non-zero exits are all the
expected global-scan TCC partial-error exit `1`, not engine defects. No
follow-up issue was filed from this run.

**Caveat:** a live developer tree changed during the 8 h run, and the machine
was heavily loaded by unrelated concurrent work, so timings are directional
only; the dedicated quiet-window numbers are in `docs/BENCHMARKS.md`.

**Remaining for #56:** multi-day daily-driver period and a repeat of the
initial dry-run review before any real-path `--apply` decision.
