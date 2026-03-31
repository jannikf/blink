#!/bin/bash

# Create a DMG for distribution

set -e
cd "$(dirname "$0")"

APP_NAME="Blink"
APP_BUNDLE="$APP_NAME.app"
DMG_NAME="$APP_NAME.dmg"
VERSION="1.0"

# Build the app bundle first
./package.sh

echo "Creating DMG..."

# Create a temporary directory for DMG contents
DMG_DIR="dmg_contents"
rm -rf "$DMG_DIR"
mkdir -p "$DMG_DIR"

# Copy app bundle
cp -R "$APP_BUNDLE" "$DMG_DIR/"

# Create Applications symlink for drag-to-install
ln -s /Applications "$DMG_DIR/Applications"

# Create DMG
rm -f "$DMG_NAME"
hdiutil create -volname "$APP_NAME" \
    -srcfolder "$DMG_DIR" \
    -ov -format UDZO \
    "$DMG_NAME"

# Cleanup
rm -rf "$DMG_DIR"

echo "✓ Created $DMG_NAME"
echo ""
echo "Users can open the DMG and drag Screenr to Applications."
