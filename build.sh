#!/bin/bash
# Builds build/MacBridge.app: a single Swift binary in an app bundle, so macOS permissions belong to "MacBridge".
#
#   ./build.sh            build for this Mac's processor
#   ./build.sh --release  build one app for Apple silicon and Intel, then package dist/MacBridge.zip (+ .sha256)
set -euo pipefail
cd "$(dirname "$0")"

RELEASE=0
[ "${1:-}" = "--release" ] && RELEASE=1

APP=build/MacBridge.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Translations: the window and the permission prompts follow the Mac's language (English when it is not one of these).
cp -R Resources/*.lproj "$APP/Contents/Resources/"

compile() { # $1 = architecture, $2 = output
  swiftc -O -swift-version 5 \
    -target "$1-apple-macos14.0" \
    -framework EventKit -framework OSAKit -lsqlite3 \
    Sources/*.swift -o "$2"
}

if [ "$RELEASE" = 1 ]; then
  OBJ=build/obj; mkdir -p "$OBJ"
  echo "Compiling for Apple silicon…"; compile arm64 "$OBJ/mac-bridge-arm64"
  echo "Compiling for Intel…";         compile x86_64 "$OBJ/mac-bridge-x86_64"
  lipo -create "$OBJ/mac-bridge-arm64" "$OBJ/mac-bridge-x86_64" -output "$APP/Contents/MacOS/mac-bridge"
  rm -rf "$OBJ"
else
  compile "$(uname -m)" "$APP/Contents/MacOS/mac-bridge"
fi

# Sign with a stable identity when there is one, so permissions survive rebuilds and updates; otherwise sign ad hoc
# (then macOS may ask for permissions again after each rebuild).
IDENTITY="${MAC_BRIDGE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application|Apple Development/ {print $2; exit}')}"
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" --identifier local.mac-bridge "$APP"
  echo "Signed with: $IDENTITY"
else
  codesign --force --sign - --identifier local.mac-bridge "$APP"
  echo "Signed ad hoc (no signing identity found)"
fi
codesign --verify --strict "$APP"
echo "Built $PWD/$APP ($(lipo -archs "$APP/Contents/MacOS/mac-bridge"))"

if [ "$RELEASE" = 1 ]; then
  mkdir -p dist
  rm -f dist/MacBridge.zip dist/MacBridge.zip.sha256
  # ditto keeps the bundle's signature, symlinks and extended attributes intact.
  ditto -c -k --keepParent "$APP" dist/MacBridge.zip
  (cd dist && shasum -a 256 MacBridge.zip > MacBridge.zip.sha256)
  echo "Packaged $PWD/dist/MacBridge.zip"
  cat dist/MacBridge.zip.sha256
fi
