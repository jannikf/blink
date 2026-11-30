#!/bin/bash

# Package Screenr as a macOS .app bundle

set -e
cd "$(dirname "$0")"

APP_NAME="Blink"
APP_BUNDLE="$APP_NAME.app"
BUNDLE_ID="com.blink.app"
VERSION="1.0"

echo "Building $APP_NAME..."

# Compile the executable
swiftc \
    -o "$APP_NAME" \
    -framework Cocoa \
    -framework Carbon \
    -framework CoreGraphics \
    -framework ScreenCaptureKit \
    -framework UserNotifications \
    -framework ServiceManagement \
    Sources/Blink/*.swift

echo "Creating app bundle..."

# Create .app bundle structure
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
cp Resources/AppIcon.icns "$APP_BUNDLE/Contents/Resources/"

# Move executable
mv "$APP_NAME" "$APP_BUNDLE/Contents/MacOS/"

# Create Info.plist
cat > "$APP_BUNDLE/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Blink needs screen recording permission to capture screenshots.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Blink needs accessibility permission for global keyboard shortcuts.</string>
</dict>
</plist>
EOF

# Create PkgInfo
echo -n "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

echo "✓ Created $APP_BUNDLE"
echo ""
echo "To run: open $APP_BUNDLE"
echo "To install: drag $APP_BUNDLE to /Applications"
