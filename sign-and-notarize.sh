#!/bin/bash

# Code sign and notarize for distribution
# Requires an Apple Developer account ($99/year)

set -e
cd "$(dirname "$0")"

APP_NAME="Blink"
APP_BUNDLE="$APP_NAME.app"
DMG_NAME="$APP_NAME.dmg"
BUNDLE_ID="com.blink.app"

# ============================================
# CONFIGURE THESE VALUES
# ============================================
# Find your signing identity: security find-identity -v -p codesigning
SIGNING_IDENTITY="Developer ID Application: Your Name (TEAM_ID)"

# App Store Connect credentials for notarization
# Create an app-specific password at https://appleid.apple.com
APPLE_ID="your@email.com"
TEAM_ID="YOUR_TEAM_ID"
APP_PASSWORD="xxxx-xxxx-xxxx-xxxx"  # App-specific password
# ============================================

echo "=== Code Signing ==="

# Build the app first
./package.sh

# Sign the app with hardened runtime (required for notarization)
codesign --force --deep --options runtime \
    --sign "$SIGNING_IDENTITY" \
    --entitlements entitlements.plist \
    "$APP_BUNDLE"

echo "✓ App signed"

# Verify signature
codesign --verify --verbose "$APP_BUNDLE"

echo ""
echo "=== Creating DMG ==="

# Create DMG
DMG_DIR="dmg_contents"
rm -rf "$DMG_DIR"
mkdir -p "$DMG_DIR"
cp -R "$APP_BUNDLE" "$DMG_DIR/"
ln -s /Applications "$DMG_DIR/Applications"

rm -f "$DMG_NAME"
hdiutil create -volname "$APP_NAME" \
    -srcfolder "$DMG_DIR" \
    -ov -format UDZO \
    "$DMG_NAME"
rm -rf "$DMG_DIR"

# Sign the DMG
codesign --force --sign "$SIGNING_IDENTITY" "$DMG_NAME"

echo "✓ DMG created and signed"

echo ""
echo "=== Notarizing ==="

# Submit for notarization
xcrun notarytool submit "$DMG_NAME" \
    --apple-id "$APPLE_ID" \
    --team-id "$TEAM_ID" \
    --password "$APP_PASSWORD" \
    --wait

# Staple the notarization ticket
xcrun stapler staple "$DMG_NAME"

echo ""
echo "✓ Done! $DMG_NAME is ready for distribution."
echo ""
echo "Users can download and install without Gatekeeper warnings."
