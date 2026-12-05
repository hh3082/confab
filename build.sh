#!/bin/zsh
# Build Confab.app and install it to ~/Applications.
# ./build.sh --no-install builds and signs build/Confab.app only (release.sh uses this).
# The app was called Roundtable before; its bundle identifier, preferences, caches and
# Keychain migration keep that name so nothing saved is lost.
set -euo pipefail
cd "$(dirname "$0")"
NO_INSTALL=0
[ "${1:-}" = "--no-install" ] && NO_INSTALL=1
# Version from the VERSION file; build number from the commit count.
VERSION="$(cat VERSION 2>/dev/null || echo 0.1.0)"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
# Xcode's SDK has Apple's on-device model (round summaries). Use it when Xcode is installed and
# its license has been accepted; otherwise build with the Command Line Tools (summaries then
# fall back to each reply's first sentences).
XCODE_DEV=/Applications/Xcode.app/Contents/Developer
if [ -d "$XCODE_DEV" ] && DEVELOPER_DIR="$XCODE_DEV" xcrun swift --version >/dev/null 2>&1; then
  export DEVELOPER_DIR="$XCODE_DEV"
  echo "Building with Xcode (on-device summaries on)"
else
  echo "Building with the Command Line Tools (on-device summaries off; accept the Xcode license to turn them on)"
fi
swift build -c release
APP=build/Confab.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Confab "$APP/Contents/MacOS/Confab"
cp icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The license travels with the app (the splash's View License opens it).
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp NOTICE "$APP/Contents/Resources/NOTICE.txt"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Confab</string>
  <key>CFBundleDisplayName</key><string>Confab</string>
  <key>CFBundleIdentifier</key><string>local.roundtable.app</string>
  <key>CFBundleExecutable</key><string>Confab</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 Harsha Honnappa. Confab is a trademark of Harsha Honnappa. Licensed under the Apache License, Version 2.0.</string>
</dict></plist>
PLIST
# Sign with a Developer ID (hardened runtime, secure timestamp) when one is in the keychain;
# otherwise ad hoc. Override with SIGN_ID="..." ./build.sh
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
if [ -n "$SIGN_ID" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
  echo "Signed with $SIGN_ID"
else
  codesign --force --deep --sign - "$APP"
  echo "Signed ad hoc (no Developer ID found)"
fi
if [ "$NO_INSTALL" = 1 ]; then echo "Built $APP $VERSION ($BUILD), not installed"; exit 0; fi
mkdir -p ~/Applications
# A running copy keeps the old code; quit it and reopen after installing.
WAS_RUNNING=0
BUSY="$HOME/Library/Caches/Roundtable/busy"
if pgrep -f "Confab.app/Contents/MacOS/Confab" >/dev/null || pgrep -f "Roundtable.app/Contents/MacOS/Roundtable" >/dev/null; then
  if [ -f "$BUSY" ] && kill -0 "$(cat "$BUSY")" 2>/dev/null; then
    echo "Confab is in the middle of a turn: not installing. Run ./build.sh again when it is idle."
    exit 1
  fi
  WAS_RUNNING=1
  osascript -e 'quit app id "local.roundtable.app"' || true
  sleep 2
fi
# The copy installed under the old name goes too.
rm -rf ~/Applications/Confab.app ~/Applications/Roundtable.app
cp -R "$APP" ~/Applications/
echo "Installed ~/Applications/Confab.app"
if [ "$WAS_RUNNING" = 1 ]; then open ~/Applications/Confab.app; echo "Restarted Confab"; fi
