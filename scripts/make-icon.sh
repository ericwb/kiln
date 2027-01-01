#!/bin/sh
# Builds Resources/Kiln.icns from scripts/make-icon.swift.
set -e
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swift scripts/make-icon.swift "$tmp/icon.png"
mkdir "$tmp/Kiln.iconset"
for s in 16 32 128 256 512; do
    sips -z $s $s "$tmp/icon.png" --out "$tmp/Kiln.iconset/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z $d $d "$tmp/icon.png" --out "$tmp/Kiln.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$tmp/Kiln.iconset" -o Resources/Kiln.icns
echo "wrote Resources/Kiln.icns"
