#!/bin/zsh
# Notarize and staple build/Roundtable.app, then zip it for distribution.
# One-time setup (asks for an app-specific password from appleid.apple.com):
#   xcrun notarytool store-credentials roundtable-notary --apple-id <your Apple ID> --team-id 3UQUHXU32R
set -euo pipefail
cd "$(dirname "$0")"
PROFILE="${NOTARY_PROFILE:-roundtable-notary}"
APP=build/Roundtable.app
codesign -dv "$APP" 2>&1 | grep -q "Authority=Developer ID Application" || { echo "Run ./build.sh first (needs a Developer ID signature)."; exit 1; }
ZIP=build/Roundtable-submit.zip
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
spctl -a -vv "$APP"
VER=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "build/Roundtable-$VER.zip"
echo "Ready to share: $(pwd)/build/Roundtable-$VER.zip"
