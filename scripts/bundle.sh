#!/bin/sh
# Builds a release binary and wraps it in build/Kiln.app.
set -e
cd "$(dirname "$0")/.."
swift build -c release --product Kiln
[ -f Resources/Kiln.icns ] || scripts/make-icon.sh
APP=build/Kiln.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Kiln "$APP/Contents/MacOS/Kiln"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/Kiln.icns "$APP/Contents/Resources/Kiln.icns"
codesign --force --sign - "$APP" >/dev/null 2>&1
echo "built $APP"
