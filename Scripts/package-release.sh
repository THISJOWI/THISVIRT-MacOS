#!/bin/zsh
# Build and package a THISVIRT release (plan §18 Phase 12).
#
# Usage:
#   ./Scripts/package-release.sh [version]
#
# Environment:
#   SIGNING_IDENTITY  Developer ID Application identity (default: ad-hoc "-")
#   NOTARIZE=1        Submit the ZIP for notarization if `notarytool` credentials
#                     are configured in the keychain (profile THISVIRT-NOTARY).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MACOS_DIR="$(dirname "$SCRIPT_DIR")"
VERSION="${1:-0.1.0-dev}"
BUILD_DIR="$MACOS_DIR/build/release"
APP="$BUILD_DIR/ThisVirt.app"
ZIP="$BUILD_DIR/ThisVirt-$VERSION.zip"
DMG="$BUILD_DIR/ThisVirt-$VERSION.dmg"
IDENTITY="${SIGNING_IDENTITY:--}"

cd "$MACOS_DIR"
xcodegen
xcodebuild -project ThisVirt.xcodeproj -scheme ThisVirt \
    -configuration Release -derivedDataPath "$BUILD_DIR/DerivedData" \
    -destination 'platform=macOS' ARCHS=arm64 build

mkdir -p "$BUILD_DIR"
rm -rf "$APP"
cp -R "$BUILD_DIR/DerivedData/Build/Products/Release/ThisVirt.app" "$APP"

codesign --force --deep --sign "$IDENTITY" \
    --entitlements "$MACOS_DIR/App/ThisVirt.entitlements" \
    --options runtime "$APP"

cp "$MACOS_DIR/RELEASE-CHANNEL-REVIEW.md" "$BUILD_DIR/"
cp "$MACOS_DIR/COMPATIBILITY-REPORT.md" "$BUILD_DIR/"

(cd "$BUILD_DIR" && ditto -c -k --sequesterRsrc --keepParent "ThisVirt.app" "ThisVirt-$VERSION.zip")
hdiutil create -volname ThisVirt -srcfolder "$APP" -ov -format UDZO "$DMG"

if [[ "${NOTARIZE:-0}" == "1" ]]; then
    xcrun notarytool submit "$ZIP" --keychain-profile THISVIRT-NOTARY --wait
    xcrun stapler staple "$APP"
fi

echo "Packaged: $ZIP"
echo "Packaged: $DMG"
echo "Signing identity: $IDENTITY"
