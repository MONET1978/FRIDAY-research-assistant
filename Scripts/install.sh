#!/bin/bash
# Installs the built app to ~/Applications (default) and launches it.
# Usage: Scripts/install.sh [--no-launch]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/.build/FRIDAY.app"
DEST_DIR="${FRIDAY_INSTALL_DIR:-${AETHER_INSTALL_DIR:-$HOME/Applications}}"
DEST="$DEST_DIR/FRIDAY.app"

if [ ! -d "$SRC" ]; then
  echo "FRIDAY.app has not been built yet. Run Scripts/build_app.sh first." >&2
  exit 1
fi

mkdir -p "$DEST_DIR"
if pgrep -x FRIDAY >/dev/null 2>&1; then
  echo "==> Stopping the running FRIDAY instance"
  pkill -x FRIDAY || true
  sleep 0.6
fi

echo "==> Installing to $DEST"
rm -rf "$DEST"
cp -R "$SRC" "$DEST"
xattr -cr "$DEST" 2>/dev/null || true
codesign --verify --strict "$DEST"

echo "==> Installed: $DEST"
if [ "${1:-}" != "--no-launch" ]; then
  open "$DEST"
fi
