#!/bin/zsh
# Assemble ScourMenuBar.app: the Blood window app plus the Blood
# `scour` engine bundled as Contents/Helpers/scour (the app's first
# discovery location after an explicit user override; see EngineLocator
# in engineclient.blood).
#
# Usage: apps/scour-menubar-blood/build-app.sh
# Env:   SCOUR_APP_OUTPUT   where to write the .app
#        SCOUR_CODESIGN_IDENTITY  codesign identity (default: ad-hoc "-")
#        BLOOD              path to the blood compiler
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h:h}"
OUTPUT="${SCOUR_APP_OUTPUT:-${SCRIPT_DIR}/.build/ScourMenuBar.app}"
IDENTITY="${SCOUR_CODESIGN_IDENTITY:--}"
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

echo "==> Building engine (release)"
ENGINE_BIN="${SCRIPT_DIR}/.build/engine/scour"
mkdir -p "${SCRIPT_DIR}/.build/engine"
(cd "${REPO_ROOT}/implementations/blood" && "$BLOOD" build --release -o "$ENGINE_BIN")

echo "==> Building menu bar app (release)"
APP_BIN="${SCRIPT_DIR}/.build/ScourMenuBar"
(cd "${SCRIPT_DIR}" && "$BLOOD" build --release -o "$APP_BIN")

echo "==> Assembling ${OUTPUT}"
rm -rf "${OUTPUT}"
mkdir -p "${OUTPUT}/Contents/MacOS" "${OUTPUT}/Contents/Helpers" "${OUTPUT}/Contents/Resources"
cp "${APP_BIN}" "${OUTPUT}/Contents/MacOS/ScourMenuBar"
cp "${ENGINE_BIN}" "${OUTPUT}/Contents/Helpers/scour"
cp "${SCRIPT_DIR}/Info.plist" "${OUTPUT}/Contents/Info.plist"
chmod +x "${OUTPUT}/Contents/MacOS/ScourMenuBar" "${OUTPUT}/Contents/Helpers/scour"

echo "==> Signing (identity: ${IDENTITY})"
codesign --force --deep --sign "${IDENTITY}" --timestamp=none "${OUTPUT}"
codesign --verify --strict "${OUTPUT}"

echo "Built ${OUTPUT}"
echo "Open it with: open \"${OUTPUT}\""
