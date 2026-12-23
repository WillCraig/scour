#!/bin/sh
# scour-scheduled-scan.sh — report-only weekly scan for launchd/cron.
#
# Runs exactly one command:
#
#     scour scan --json --root "$SCOUR_ROOT"
#
# writing the JSON report to a dated file under "$SCOUR_REPORT_DIR".
# It never passes --apply, never runs `scour clean`, and there is no
# daemon in the scour engine: launchd (or cron) is the scheduler, this
# script is the whole scheduled job. `scour scan` never modifies
# anything, so a scheduled run cannot delete, trash, or mutate the
# scanned tree. See packaging/scheduled/README.md for install steps,
# customization, and uninstall.
#
# Environment overrides (set them in the launchd plist's
# EnvironmentVariables, or export them for cron):
#   SCOUR_BIN         scour binary to run
#                     (default: `scour` on PATH, then /opt/homebrew/bin/scour,
#                      then /usr/local/bin/scour)
#   SCOUR_ROOT        root to scan (default: $HOME/Developer)
#   SCOUR_REPORT_DIR  report directory (default: $HOME/Library/Logs/scour)
#
# Exit status is scour's exit status: 0 = clean scan, 1 = scan completed
# with partial errors (the JSON report is still written; see its
# "errors" field), 2+ = usage/config error (the report file may then
# contain error text instead of a scan document — check the launchd log).

set -eu

# Reports contain absolute home-directory paths; keep them owner-only.
umask 077

SCOUR_BIN="${SCOUR_BIN:-}"
if [ -z "$SCOUR_BIN" ]; then
    if command -v scour >/dev/null 2>&1; then
        SCOUR_BIN=$(command -v scour)
    elif [ -x /opt/homebrew/bin/scour ]; then
        SCOUR_BIN=/opt/homebrew/bin/scour
    elif [ -x /usr/local/bin/scour ]; then
        SCOUR_BIN=/usr/local/bin/scour
    else
        echo "scour-scheduled-scan: scour binary not found (set SCOUR_BIN=/path/to/scour)" >&2
        exit 2
    fi
fi

SCOUR_ROOT="${SCOUR_ROOT:-$HOME/Developer}"
SCOUR_REPORT_DIR="${SCOUR_REPORT_DIR:-$HOME/Library/Logs/scour}"

if [ ! -d "$SCOUR_ROOT" ]; then
    echo "scour-scheduled-scan: scan root is not a directory: $SCOUR_ROOT" >&2
    exit 2
fi

mkdir -p "$SCOUR_REPORT_DIR"
stamp=$(date +%Y%m%d-%H%M%S)
report="$SCOUR_REPORT_DIR/scan-$stamp.json"

# Report only: scan --json, no --apply, no clean, no global-caches opt-in
# by default (the scan stays confined to SCOUR_ROOT).
rc=0
"$SCOUR_BIN" scan --json --root "$SCOUR_ROOT" > "$report" || rc=$?

echo "scour-scheduled-scan: wrote $report (scour exit $rc)"
exit "$rc"
