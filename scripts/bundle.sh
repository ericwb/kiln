#!/bin/bash
# Builds a release binary and wraps it in Kiln.app.
#
#   scripts/bundle.sh                  # this Mac's architecture → build/Kiln.app
#   ARCH=x86_64 scripts/bundle.sh      # Intel build → build/x86_64/Kiln.app
#   (cross-architecture builds, and all builds on CI, go to build/<arch>/)
#
# Environment:
#   ARCH           arm64 | x86_64 (default: this Mac's)
#   VERSION        sets CFBundleShortVersionString, e.g. 1.0.0 (default: Info.plist's)
#   BUILD_NUMBER   sets CFBundleVersion
#   SIGN_IDENTITY  codesigning identity (default: "-", ad hoc)
set -euo pipefail
cd "$(dirname "$0")/.."

native="$(uname -m)"
arch="${ARCH:-$native}"
case "$arch" in arm64|x86_64) ;; *) echo "ARCH must be arm64 or x86_64" >&2; exit 1 ;; esac
out=build
if [ "$arch" != "$native" ] || [ -n "${CI:-}" ]; then out="build/$arch"; fi

swift build -c release --arch "$arch" --product Kiln
bin="$(swift build -c release --arch "$arch" --show-bin-path)/Kiln"
[ -f Resources/Kiln.icns ] || scripts/make-icon.sh
app="$out/Kiln.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/bin"
cp "$bin" "$app/Contents/MacOS/Kiln"
cp Resources/Info.plist "$app/Contents/Info.plist"
if [ -n "${VERSION:-}" ]; then plutil -replace CFBundleShortVersionString -string "$VERSION" "$app/Contents/Info.plist"; fi
if [ -n "${BUILD_NUMBER:-}" ]; then plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$app/Contents/Info.plist"; fi
cp Resources/Kiln.icns "$app/Contents/Resources/Kiln.icns"
# The command-line launcher, which Homebrew links as `kiln`.
cp bin/kiln "$app/Contents/Resources/bin/kiln"
chmod +x "$app/Contents/Resources/bin/kiln"

codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --deep --strict "$app"
echo "built $app ($arch)"
