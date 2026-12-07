#!/bin/bash
# Installs (or updates) MacBridge from the latest GitHub release. Nothing to build.
#
#   curl -fsSL https://raw.githubusercontent.com/efey1ldirim/mac-bridge/main/install.sh | bash
#
# Optional: MACBRIDGE_VERSION=v1.0.0 to pick a release, MACBRIDGE_INSTALL_DIR=/some/folder to install elsewhere.
set -euo pipefail

REPO="efey1ldirim/mac-bridge"
VERSION="${MACBRIDGE_VERSION:-latest}"
if [ "$VERSION" = "latest" ]; then
  BASE="https://github.com/$REPO/releases/latest/download"
else
  BASE="https://github.com/$REPO/releases/download/$VERSION"
fi

fail() { echo "MacBridge: $*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || fail "MacBridge runs on macOS only."
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
[ "$MAJOR" -ge 14 ] || fail "MacBridge needs macOS 14 (Sonoma) or later."

# /Applications when it is writable, otherwise ~/Applications.
DEST="${MACBRIDGE_INSTALL_DIR:-/Applications}"
if [ -z "${MACBRIDGE_INSTALL_DIR:-}" ] && [ ! -w "$DEST" ]; then DEST="$HOME/Applications"; fi
mkdir -p "$DEST"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "Downloading MacBridge ($VERSION)…"
curl -fL --progress-bar "$BASE/MacBridge.zip" -o "$TMP/MacBridge.zip" || fail "download failed."
curl -fsSL "$BASE/MacBridge.zip.sha256" -o "$TMP/MacBridge.zip.sha256" || fail "could not download the checksum."

# The download must match the checksum published with the release.
EXPECTED="$(awk '{print $1}' "$TMP/MacBridge.zip.sha256")"
ACTUAL="$(shasum -a 256 "$TMP/MacBridge.zip" | awk '{print $1}')"
[ -n "$EXPECTED" ] && [ "$EXPECTED" = "$ACTUAL" ] || fail "checksum mismatch; the download was not installed."

ditto -x -k "$TMP/MacBridge.zip" "$TMP/unzipped"
APP="$TMP/unzipped/MacBridge.app"
[ -d "$APP" ] || fail "the download does not contain MacBridge.app."
codesign --verify --strict "$APP" 2>/dev/null || fail "the app's code signature is not valid; it was not installed."

# Close the MacBridge window if it is open, so the new copy opens below. The MacBridge servers Claude runs are left
# alone; Claude starts the new copy the next time it launches them.
osascript -e 'if application id "local.mac-bridge" is running then tell application id "local.mac-bridge" to quit' >/dev/null 2>&1 || true
sleep 1

rm -rf "$DEST/MacBridge.app"
ditto "$APP" "$DEST/MacBridge.app"
# A file downloaded by curl is not quarantined; clear the flag anyway so macOS opens it without a warning.
xattr -dr com.apple.quarantine "$DEST/MacBridge.app" 2>/dev/null || true

echo "Installed: $DEST/MacBridge.app"
echo "Opening MacBridge: connect Claude, then the apps you want."
open "$DEST/MacBridge.app"
