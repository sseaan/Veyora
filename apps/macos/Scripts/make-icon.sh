#!/bin/bash
# Builds Resources/AppIcon.icns from the shared square artwork.
#
# The master PNG is masked into Apple's 824/1024 squircle grid, then every
# iconset size is derived from it, so the icon stays sharp in the Dock, the
# Finder and the About window.
#
# usage: ./Scripts/make-icon.sh [source.png] [output.icns]
set -euo pipefail

cd "$(dirname "$0")/.."

SOURCE="${1:-../../docs/images/icon.png}"
OUTPUT="${2:-Resources/AppIcon.icns}"

if [ ! -f "$SOURCE" ]; then
    echo "missing source artwork: $SOURCE" >&2
    exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

ICONSET="$WORK_DIR/AppIcon.iconset"
MASTER="$WORK_DIR/icon_1024.png"
mkdir -p "$ICONSET" "$(dirname "$OUTPUT")"

swift Scripts/make-icon.swift "$SOURCE" "$MASTER"

for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$MASTER" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$MASTER" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done

iconutil -c icns "$ICONSET" -o "$OUTPUT"
echo "built $OUTPUT"
