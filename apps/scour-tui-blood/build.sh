#!/bin/zsh
# Build the scour-tui binary (Blood pkg/tui app, issue #82 S0).
# The scour engine is discovered at runtime ($SCOUR_ENGINE, sibling
# binary, then PATH) — nothing is bundled in S0.
#
# Usage: apps/scour-tui-blood/build.sh
# Env:   SCOUR_TUI_OUTPUT   where to write the binary
#        BLOOD              path to the blood compiler (pinned 0.0.28)
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
OUTPUT="${SCOUR_TUI_OUTPUT:-${SCRIPT_DIR}/.build/scour-tui}"
BLOOD="${BLOOD:-}"
if [ -z "$BLOOD" ]; then
  if command -v blood >/dev/null 2>&1; then
    BLOOD=$(command -v blood)
  elif [ -x "$HOME/.blood/bin/blood" ]; then
    BLOOD="$HOME/.blood/bin/blood"
  else
    echo "error: blood compiler not found (set BLOOD=/path/to/blood)" >&2
    exit 2
  fi
fi

mkdir -p "${SCRIPT_DIR}/.build"
(cd "${SCRIPT_DIR}" && "$BLOOD" build --release -o "$OUTPUT")
chmod +x "$OUTPUT"
echo "Built ${OUTPUT}"
echo "Run it in a terminal with a scour engine on PATH (or SCOUR_ENGINE set): ${OUTPUT}"
