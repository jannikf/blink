#!/bin/bash

# Build script for Screenr
# This script compiles the Swift menubar screenshot app

set -e

cd "$(dirname "$0")"

# Check for the duplicate modulemap bug in Command Line Tools (only if Xcode is not installed)
if [ ! -d "/Applications/Xcode.app" ] && \
   [ -f "/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap" ] && \
   [ -f "/Library/Developer/CommandLineTools/usr/include/swift/bridging.modulemap" ]; then
    echo "⚠️  Detected duplicate modulemap files in Command Line Tools."
    echo "   This is a known bug that prevents Swift compilation."
    echo ""
    echo "To fix, run one of these commands:"
    echo ""
    echo "Option 1 - Rename the duplicate file:"
    echo "  sudo mv /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap \\"
    echo "          /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap.bak"
    echo ""
    echo "Option 2 - Reinstall Command Line Tools:"
    echo "  sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install"
    echo ""
    echo "Option 3 - Install full Xcode from the App Store"
    echo ""
    exit 1
fi

echo "Building Blink..."

swiftc \
    -o Blink \
    -framework Cocoa \
    -framework Carbon \
    -framework CoreGraphics \
    -framework ScreenCaptureKit \
    -framework UserNotifications \
    -framework ServiceManagement \
    -framework AVFoundation \
    -framework CoreVideo \
    Sources/Blink/*.swift

# Create .app bundle
mkdir -p Blink.app/Contents/MacOS
mkdir -p Blink.app/Contents/Resources
cp Blink Blink.app/Contents/MacOS/Blink
cp Resources/Info.plist Blink.app/Contents/Info.plist

echo "✓ Build complete! Run: open Blink.app"
echo ""
echo "Note: The app requires Screen Recording permission."
echo "      Go to System Preferences > Privacy & Security > Screen Recording"
echo "      and grant access to Blink."
