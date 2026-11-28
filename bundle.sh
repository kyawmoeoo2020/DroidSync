#!/bin/bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"

APP_NAME="DroidSync.app"
APP_DIR="$DIR/build/$APP_NAME"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/droidsync-build.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> Building DroidSync (Release, arm64)..."
swift build -c release --arch arm64
ARM_BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
cp "$ARM_BIN_DIR/DroidSync" "$TMP_DIR/DroidSync-arm64"

echo "==> Building DroidSync (Release, x86_64)..."
swift build -c release --arch x86_64
X86_BIN_DIR="$(swift build -c release --arch x86_64 --show-bin-path)"
cp "$X86_BIN_DIR/DroidSync" "$TMP_DIR/DroidSync-x86_64"

echo "==> Creating universal binary..."
lipo -create "$TMP_DIR/DroidSync-arm64" "$TMP_DIR/DroidSync-x86_64" -output "$TMP_DIR/DroidSync"

echo "==> Creating macOS App Bundle at $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS" "$RESOURCES"

cp "$TMP_DIR/DroidSync" "$MACOS/DroidSync"
cp "$DIR/Info.plist" "$CONTENTS/Info.plist"
chmod +x "$MACOS/DroidSync"

if [ -f "$DIR/Resources/AppIcon.icns" ]; then
    cp "$DIR/Resources/AppIcon.icns" "$RESOURCES/AppIcon.icns"
fi

if [ -f "$DIR/Resources/DroidSync_Logo.png" ]; then
    cp "$DIR/Resources/DroidSync_Logo.png" "$RESOURCES/DroidSync_Logo.png"
fi

# Copy the SPM resource bundle (used by Bundle.module lookups).
if [ -d "$ARM_BIN_DIR/DroidSync_DroidSync.bundle" ]; then
    cp -R "$ARM_BIN_DIR/DroidSync_DroidSync.bundle" "$RESOURCES/"
fi

echo "==> Signing App Bundle..."
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
if [ "$SIGN_IDENTITY" = "-" ]; then
    echo "    No CODESIGN_IDENTITY set; using an ad-hoc signature."
    echo "    Ad-hoc builds are for local use only and will trigger Gatekeeper warnings when downloaded."
    codesign --force --sign - "$APP_DIR"
else
    echo "    Signing with Developer ID: $SIGN_IDENTITY"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_DIR"
fi

codesign --verify --strict --verbose=2 "$APP_DIR"

echo "==> Done! App bundle created at:"
echo "    $APP_DIR"
echo "    Architectures: $(lipo -archs "$MACOS/DroidSync")"
echo "You can launch it with: open \"$APP_DIR\""
