#!/bin/bash
#
# Build Blink.app
#
#   ./build.sh            build Blink.app in the project folder
#   ./build.sh install    build, copy to /Applications and (re)start it
#
# Code signing: macOS ties the Screen Recording permission to the app's signature.
# An ad-hoc signature changes on every build, so macOS forgets the permission each time.
# To keep the permission across rebuilds, Blink is signed with a stable identity, picked in order:
#   1. $BLINK_SIGN_IDENTITY (name or SHA-1 hash of any code-signing identity)
#   2. a "Developer ID Application" certificate — the same identity as the published
#      releases, so the permission carries over between local builds and releases
#   3. a certificate named "Blink Developer" (self-signed, made in Keychain Access →
#      Certificate Assistant → Create a Certificate…, type "Code Signing")
#   4. the first "Apple Development" certificate in your keychain
# Only if none exist is the app signed ad-hoc.
#
# Environment:
#   BLINK_VERSION=1.2.3   set the version in Info.plist (used by scripts/release.sh)
#   BLINK_RELEASE=1       add a secure timestamp to the signature (required for notarization)

set -euo pipefail
cd "$(dirname "$0")"

APP="Blink.app"
BUILD_DIR=".build/blink"
mkdir -p "$BUILD_DIR"

echo "Building Blink…"
if ! swiftc \
    -O \
    -swift-version 5 \
    -target "$(uname -m)-apple-macos15.0" \
    -module-name Blink \
    -o "$BUILD_DIR/Blink" \
    $(find Sources/Blink -name '*.swift' | sort); then
    if grep -qs "SwiftBridging" /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap 2>/dev/null; then
        echo ""
        echo "If the errors mention \"redefinition of module 'SwiftBridging'\", your Command Line Tools have a known bug:"
        echo "  sudo mv /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap \\"
        echo "          /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap.bak"
    fi
    exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD_DIR/Blink" "$APP/Contents/MacOS/Blink"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ "${BLINK_RELEASE:-}" != "1" ]; then
    # Local builds aren't replaced by the published release automatically (see Updater.swift).
    /usr/libexec/PlistBuddy -c "Add :BlinkDevelopmentBuild bool true" "$APP/Contents/Info.plist"
fi
if [ -n "${BLINK_VERSION:-}" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $BLINK_VERSION" \
                            -c "Set :CFBundleVersion $BLINK_VERSION" "$APP/Contents/Info.plist"
fi
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# Keep the stand-alone binary in the project root for backwards compatibility.
cp "$BUILD_DIR/Blink" Blink

IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
IDENTITY="${BLINK_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(grep '"Developer ID Application:' <<<"$IDENTITIES" | head -1 | awk '{print $2}' || true)"
fi
if [ -z "$IDENTITY" ] && grep -q '"Blink Developer"' <<<"$IDENTITIES"; then
    IDENTITY="Blink Developer"
fi
if [ -z "$IDENTITY" ]; then
    # Use the hash: several certificates can share the same "Apple Development: …" name.
    IDENTITY="$(grep '"Apple Development:' <<<"$IDENTITIES" | head -1 | awk '{print $2}' || true)"
fi
if [ -n "$IDENTITY" ]; then
    TIMESTAMP="--timestamp=none"
    [ "${BLINK_RELEASE:-}" = "1" ] && TIMESTAMP="--timestamp"
    codesign --force --options runtime "$TIMESTAMP" --entitlements entitlements.plist --sign "$IDENTITY" "$APP"
    NAME="$(grep -F "$IDENTITY" <<<"$IDENTITIES" | head -1 | sed -E 's/.*"(.*)".*/\1/')"
    echo "✓ Signed with \"${NAME:-$IDENTITY}\" — Screen Recording permission survives rebuilds."
else
    codesign --force --deep --entitlements entitlements.plist --sign - "$APP"
    echo "⚠️  Ad-hoc signed. macOS may ask for Screen Recording permission again after each rebuild."
    echo "   See the comment at the top of build.sh to set up a stable signing identity."
fi

echo "✓ Built $APP"

if [ "${1:-}" = "install" ]; then
    echo "Installing to /Applications…"
    pkill -x Blink 2>/dev/null && sleep 1 || true
    rm -rf "/Applications/$APP"
    cp -R "$APP" /Applications/
    open "/Applications/$APP"
    echo "✓ Installed and started /Applications/$APP"
else
    echo "  Run: open $APP     (or ./build.sh install)"
fi
