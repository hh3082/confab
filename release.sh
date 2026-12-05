#!/bin/zsh
# Build a notarized, stapled disk image of Confab in dist/.
#
#   ./release.sh                  build, notarize the app and the disk image, staple both
#   ./release.sh --skip-notarize  build and sign only (a check that needs no credentials)
#
# Needs a "Developer ID Application" certificate in the login keychain, and notarytool
# credentials stored once under the profile name in NOTARY_PROFILE (default roundtable-notary, the
# name stored before the app was renamed):
#
#   xcrun notarytool store-credentials roundtable-notary --apple-id <Apple ID> --team-id 3UQUHXU32R
#
# notarytool asks for an app-specific password (made at account.apple.com) and keeps it in the
# keychain; this script never sees it. The version comes from VERSION and the build number
# from the commit count (see build.sh).
set -euo pipefail
cd "$(dirname "$0")"

SKIP=0
[ "${1:-}" = "--skip-notarize" ] && SKIP=1
PROFILE="${NOTARY_PROFILE:-roundtable-notary}"
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
if [ -z "$SIGN_ID" ]; then
  echo "No Developer ID Application certificate in the keychain; a release needs one." >&2
  exit 1
fi
if [ "$SKIP" = 0 ] && ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
  echo "No notarytool credentials under the profile \"$PROFILE\". Store them once with:" >&2
  echo "  xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id 3UQUHXU32R" >&2
  exit 2
fi

SIGN_ID="$SIGN_ID" ./build.sh --no-install
APP=build/Confab.app
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$APP/Contents/Info.plist")

# The notary service rejects code without the hardened runtime or a secure timestamp.
codesign --verify --strict --verbose=2 "$APP"
INFO=$(codesign -dv --verbose=2 "$APP" 2>&1)
print -r -- "$INFO" | grep -q 'flags=0x10000(runtime)' || { echo "The app is not signed with the hardened runtime." >&2; exit 1; }
print -r -- "$INFO" | grep -q '^Timestamp=' || { echo "The app signature has no secure timestamp." >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

notarize() {   # notarize <file> <label>: submit, wait, and stop with Apple's log on rejection
  local out="$WORK/$2.json"
  echo "Submitting $2 to Apple's notary service (this usually takes a few minutes)"
  xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json > "$out" || true
  local stat=$(/usr/bin/plutil -extract status raw -o - "$out" 2>/dev/null || echo "unknown")
  local id=$(/usr/bin/plutil -extract id raw -o - "$out" 2>/dev/null || echo "")
  if [ "$stat" != "Accepted" ]; then
    echo "Notarization of $2 ended with status: $stat" >&2
    [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || cat "$out" >&2
    exit 3
  fi
  echo "Notarized $2 (submission $id)"
}

if [ "$SKIP" = 0 ]; then
  # 1. The app itself, so that a copy dragged out of the disk image opens offline too.
  ditto -c -k --keepParent "$APP" "$WORK/Confab.zip"
  notarize "$WORK/Confab.zip" app
  xcrun stapler staple "$APP"
fi

# 2. The disk image: the app and a link to /Applications.
mkdir -p "$WORK/stage" dist
cp -R "$APP" "$WORK/stage/"
ln -s /Applications "$WORK/stage/Applications"
DMG="dist/Confab-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Confab $VERSION" -srcfolder "$WORK/stage" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
codesign --verify --verbose=2 "$DMG"

if [ "$SKIP" = 0 ]; then
  notarize "$DMG" "disk image"
  xcrun stapler staple "$DMG"
  # 3. Check as Gatekeeper does on another Mac.
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
  spctl --assess --type execute --verbose=2 "$APP"
  echo "Release ready: $DMG ($VERSION, build $BUILD)"
else
  echo "Signed, not notarized: $DMG ($VERSION, build $BUILD). Gatekeeper will refuse it on other Macs until it is notarized."
fi
shasum -a 256 "$DMG"
