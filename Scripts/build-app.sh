#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
APP_NAME="LipSync"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${ROOT_DIR}"

echo "==> Building ${APP_NAME} (${CONFIG})..."
swift build -c "${CONFIG}"

BIN_PATH="$(swift build -c "${CONFIG}" --show-bin-path)/${APP_NAME}"
if [[ ! -x "${BIN_PATH}" ]]; then
    echo "error: expected binary at ${BIN_PATH}" >&2
    exit 1
fi

echo "==> Packaging ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
cp "${ROOT_DIR}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"
if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

# Copy any SwiftPM resource bundles produced alongside the executable
BIN_DIR="$(dirname "${BIN_PATH}")"
find "${BIN_DIR}" -maxdepth 1 -name "*.bundle" -exec cp -R {} "${RESOURCES_DIR}/" \;

# Prefer developer signing identity (by SHA-1 to avoid ambiguity across keychains)
# when unlocked so TCC permissions (Microphone & Accessibility) survive rebuilds.
SIGN_IDENTITY="${LIPSYNC_SIGN_IDENTITY:-}"
if [[ -z "${SIGN_IDENTITY}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development:/ {print $2; exit}' || true)"
fi

if [[ -n "${SIGN_IDENTITY}" ]]; then
    echo "==> Code signing with '${SIGN_IDENTITY}'..."
    if ! codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}" 2>/dev/null; then
        echo "==> Developer signing unavailable (keychain likely locked over SSH); using ad-hoc signature..."
        codesign --force --deep --sign - "${APP_BUNDLE}"
        echo "==> Note: ad-hoc rebuilds change cdhash; if Accessibility stops working, run:"
        echo "    tccutil reset Accessibility com.jakobevangelista.lipsync"
    fi
else
    echo "==> Code signing ad-hoc..."
    codesign --force --deep --sign - "${APP_BUNDLE}"
fi

touch "${APP_BUNDLE}"
echo "==> Built ${APP_BUNDLE}"
