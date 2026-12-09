#!/usr/bin/env bash
set -euo pipefail

# Build, sign (Developer ID + Hardened Runtime), package (.dmg), notarize, and staple ReelBrief for macOS.
#
# Prerequisites (one-time setup):
#   1. Install your "Developer ID Application" certificate in Keychain Access.
#   2. Store notarization credentials once:
#        xcrun notarytool store-credentials "ReelBriefNotary" \
#          --apple-id "you@example.com" \
#          --team-id "YOUR_TEAM_ID" \
#          --password "xxxx-xxxx-xxxx-xxxx"
#
# Usage:
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
#   NOTARY_PROFILE="ReelBriefNotary" \
#   ./scripts/release-macos.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

SIGN_IDENTITY="${SIGN_IDENTITY:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
APP_BUNDLE="$HOME/Applications/ReelBrief.app"
DIST_DIR="$REPO_ROOT/dist"

if [[ -z "$SIGN_IDENTITY" || "$SIGN_IDENTITY" == "-" ]]; then
    echo "ERROR: Set SIGN_IDENTITY to your 'Developer ID Application: ...' identity." >&2
    echo "Run 'security find-identity -v -p codesigning' to list installed identities." >&2
    exit 1
fi

if [[ -z "$NOTARY_PROFILE" ]]; then
    echo "ERROR: Set NOTARY_PROFILE to your xcrun notarytool keychain profile name." >&2
    exit 1
fi

echo "==> 1/5 Building & signing ReelBrief.app with Developer ID + Hardened Runtime..."
SIGN_IDENTITY="$SIGN_IDENTITY" "$SCRIPT_DIR/build-app.sh"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist")"
DMG_PATH="$DIST_DIR/ReelBrief-$VERSION-macos.dmg"

echo "==> 2/5 Staging ${DMG_PATH##*/}..."
mkdir -p "$DIST_DIR"
rm -f "$DMG_PATH"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

cp -R "$APP_BUNDLE" "$STAGE_DIR/ReelBrief.app"
ln -s /Applications "$STAGE_DIR/Applications"

hdiutil create \
    -volname "ReelBrief" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

echo "==> 3/5 Signing ${DMG_PATH##*/}..."
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"

echo "==> 4/5 Submitting ${DMG_PATH##*/} to Apple Notarization service..."
xcrun notarytool submit "$DMG_PATH" \
    --keychain-profile "$NOTARY_PROFILE" \
    --wait

echo "==> 5/5 Stapling notarization ticket & verifying Gatekeeper..."
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"
spctl -a -vv -t open --context context:primary-signature "$DMG_PATH"

echo ""
echo "Release ready: $DMG_PATH"
