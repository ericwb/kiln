#!/bin/bash
# Checks a built Kiln.app: architecture, signature and command-line launcher.
#   scripts/verify-app.sh build/arm64/Kiln.app arm64
set -euo pipefail
APP="$1"; ARCH="$2"
fail() { echo "$1" >&2; exit 1; }

archs="$(lipo -archs "$APP/Contents/MacOS/Kiln")"
[ "$archs" = "$ARCH" ] || fail "expected $ARCH binary, got $archs"
codesign --verify --deep --strict --verbose=1 "$APP"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
[ -x "$APP/Contents/Resources/bin/kiln" ] || fail "missing the kiln launcher"
echo "OK: $APP is a signed $ARCH build ($(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist"))"
