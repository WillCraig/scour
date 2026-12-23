# Scheduled scan report (launchd / cron example)

A report-only weekly summary of reclaimable space, produced by an
external scheduler invoking the engine — there is **no daemon in the
scour engine**, and this job **never deletes anything**:

- the wrapper runs exactly `scour scan --json --root <root>`
  (never `--apply`, never `scour clean`),
- `scour scan` never modifies anything, so a scheduled run cannot
  mutate the scanned tree,
- output goes to a dated JSON report file
  (`~/Library/Logs/scour/scan-YYYYMMDD-HHMMSS.json` by default,
  mode 0600 via `umask 077`).

Exit status is scour's: `0` clean, `1` partial errors (report still
written; see its `errors` field), `2+` usage/config error (check the
launchd log; the file may then hold error text, not a scan document).

## Files

| File | Purpose |
|---|---|
| `scour-scheduled-scan.sh` | The whole job: locate `scour`, run `scan --json`, write the dated report. |
| `com.example.scour.scheduled-scan.plist` | launchd template: weekly, Monday 09:00 local time. Placeholders to edit before loading. |

## Install (launchd)

Prerequisite: a working `scour` binary (Homebrew-from-source formula in
`packaging/homebrew/`, or a manual Blood build — see
`packaging/README.md`). Check `scour doctor` once interactively first.

```sh
# 1. Install the wrapper script.
mkdir -p "$HOME/Library/Application Support/scour" "$HOME/Library/Logs/scour"
cp packaging/scheduled/scour-scheduled-scan.sh \
   "$HOME/Library/Application Support/scour/"
chmod +x "$HOME/Library/Application Support/scour/scour-scheduled-scan.sh"

# 2. Edit the plist template, then install it:
#    - replace every REPLACE_ME with your macOS username,
#    - replace the Label (com.example.scour.scheduled-scan) with your own
#      reverse-domain label, and rename the file to "<Label>.plist",
#    - confirm ProgramArguments points at the script copy from step 1.
cp packaging/scheduled/com.example.scour.scheduled-scan.plist \
   "$HOME/Library/LaunchAgents/<Label>.plist"
plutil -lint "$HOME/Library/LaunchAgents/<Label>.plist"

# 3. Load it and run it once on demand to verify end to end.
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/<Label>.plist"
launchctl kickstart -k "gui/$(id -u)/<Label>"
ls -t "$HOME/Library/Logs/scour" | head
python3 -m json.tool "$HOME/Library/Logs/scour"/scan-*.json | head -40
tail "$HOME/Library/Logs/scour/launchd.out.log" \
     "$HOME/Library/Logs/scour/launchd.err.log"
```

If the report's `errors` array names unreadable Library paths, that is
macOS privacy protection (Full Disk Access), not a scan failure to
work around with flags: the default job is confined to
`~/Developer`, which usually needs no extra access. Global-scope
categories (`--include-global-caches`, Library caches, DerivedData)
under launchd may need Full Disk Access granted to the responsible
binary (`/bin/sh` for this wrapper); grant it only if you also add
that opt-in (next section).

## Customizing

Environment variables (plist `EnvironmentVariables`, or export for
cron): `SCOUR_BIN` (default: `scour` on PATH, then
`/opt/homebrew/bin/scour`, then `/usr/local/bin/scour`),
`SCOUR_ROOT` (default: `$HOME/Developer`), `SCOUR_REPORT_DIR`
(default: `$HOME/Library/Logs/scour`).

The template deliberately scans only the root — no
`--include-global-caches` — so the weekly report covers project-local
artifacts, stays inside `--root` confinement, and needs no deletion
authority at all. To also report known caches outside the root, edit
your installed copy of the script's scan line to add
`--include-global-caches` (still report-only; read the Full Disk
Access note above). Never add `--apply` here: that would turn a
report into a cleanup job.

Reports accumulate one file per week and are never pruned by this
template; delete old `scan-*.json` files whenever you like. Reports
contain absolute paths — that is why the script sets `umask 077`.

The schedule is Monday 09:00 (`StartCalendarInterval` Weekday 1,
Hour 9, Minute 0). Edit it in the plist before loading if you want a
different time; `RunAtLoad` is false, so loading the job does not run
it immediately (use `kickstart` above for a one-off test).

## Cron alternative

Cron works too — same wrapper script, no plist:

```cron
# Weekly, Monday 09:00. Adjust PATH/SCOUR_* if scour is not at the
# Homebrew locations the script checks.
0 9 * * 1 PATH=/opt/homebrew/bin:/usr/bin:/bin /bin/sh "$HOME/Library/Application Support/scour/scour-scheduled-scan.sh"
```

## Uninstall

```sh
launchctl bootout "gui/$(id -u)/<Label>"
rm "$HOME/Library/LaunchAgents/<Label>.plist"
rm -r "$HOME/Library/Application Support/scour" "$HOME/Library/Logs/scour"
```
