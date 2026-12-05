#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MAC_HOST="${MAC_HOST:?Set MAC_HOST to your Mac SSH/Tailscale host (e.g. MAC_HOST=my-mac ./Scripts/sync-and-run.sh)}"
REMOTE_DIR="${REMOTE_DIR:-~/personal/lip-sync}"
CONFIG="${1:-release}"

echo "==> Syncing to ${MAC_HOST}:${REMOTE_DIR}..."
ssh "${MAC_HOST}" "mkdir -p ${REMOTE_DIR}"
rsync -az --delete \
    --exclude '.build' \
    --exclude 'build' \
    --exclude '.git' \
    --exclude '.DS_Store' \
    "${ROOT_DIR}/" "${MAC_HOST}:${REMOTE_DIR}/"

echo "==> Building and launching on ${MAC_HOST}..."
ssh "${MAC_HOST}" "cd ${REMOTE_DIR} && ./Scripts/build-app.sh ${CONFIG} && pkill -x LipSync || true; open ./build/LipSync.app"
