#!/bin/zsh
# Assemble ScourMenuBar.app: the menu bar app plus the built `scour`
# engine bundled as Contents/Helpers/scour (the app's first discovery
# location after an explicit user override; see EngineLocator).
#
# Usage: apps/scour-menubar/build-app.sh
# Env:   SCOUR_APP_OUTPUT   where to write the .app
#        SCOUR_CODESIGN_IDENTITY  codesign identity (default: ad-hoc "-")
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h:h}"
OUTPUT="${SCOUR_APP_OUTPUT:-${SCRIPT_DIR}/.build/ScourMenuBar.app}"
IDENTITY="${SCOUR_CODESIGN_IDENTITY:--}"

echo "==> Building engine (release)"
(cd "${REPO_ROOT}/implementations/swift-cpp" && swift build -c release)
ENGINE_BIN="$(cd "${REPO_ROOT}/implementations/swift-cpp" && swift build -c release --show-bin-path)/scour"

echo "==> Building menu bar app (release)"
(cd "${SCRIPT_DIR}" && swift build -c release)
APP_BIN_DIR="$(cd "${SCRIPT_DIR}" && swift build -c release --show-bin-path)"
APP_BIN="${APP_BIN_DIR}/ScourMenuBar"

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
