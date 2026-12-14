#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_NAME="Codex Switcher.app"
BUILD_DIR="$ROOT_DIR/build"
DIST_DIR="$ROOT_DIR/dist"
UNIVERSAL=false

if [ "${1:-}" = "--universal" ]; then
  UNIVERSAL=true
fi

rm -rf "$BUILD_DIR" "$DIST_DIR"
mkdir -p "$BUILD_DIR/$APP_NAME/Contents/MacOS" "$BUILD_DIR/$APP_NAME/Contents/Resources" "$DIST_DIR"

MODULE_CACHE="${TMPDIR:-/tmp}/codex-switcher-module-cache"
mkdir -p "$MODULE_CACHE"

if [ "$UNIVERSAL" = true ]; then
  echo "==> Building universal binary (arm64 + x86_64)..."
  swiftc -O -target arm64-apple-macos13.0 -module-cache-path "$MODULE_CACHE" -framework Cocoa \
    "$ROOT_DIR/src/CodexSwitcher.swift" -o "$BUILD_DIR/CodexSwitcher-arm64"
  swiftc -O -target x86_64-apple-macos13.0 -module-cache-path "$MODULE_CACHE" -framework Cocoa \
    "$ROOT_DIR/src/CodexSwitcher.swift" -o "$BUILD_DIR/CodexSwitcher-x86_64"
  lipo -create "$BUILD_DIR/CodexSwitcher-arm64" "$BUILD_DIR/CodexSwitcher-x86_64" \
    -output "$BUILD_DIR/$APP_NAME/Contents/MacOS/CodexSwitcher"
  ZIP_NAME="Codex-Switcher-macOS-universal.zip"
else
  echo "==> Building native binary ($(uname -m))..."
  swiftc -O -module-cache-path "$MODULE_CACHE" -framework Cocoa \
    "$ROOT_DIR/src/CodexSwitcher.swift" -o "$BUILD_DIR/$APP_NAME/Contents/MacOS/CodexSwitcher"
  ZIP_NAME="Codex-Switcher-macOS-$(uname -m).zip"
fi

chmod 755 "$BUILD_DIR/$APP_NAME/Contents/MacOS/CodexSwitcher"
cp "$ROOT_DIR/resources/Info.plist" "$BUILD_DIR/$APP_NAME/Contents/Info.plist"

echo "==> Signing app bundle (ad-hoc)..."
codesign --force --deep --sign - "$BUILD_DIR/$APP_NAME"

echo "==> Creating release archive $DIST_DIR/$ZIP_NAME..."
ditto -c -k --sequesterRsrc --keepParent "$BUILD_DIR/$APP_NAME" "$DIST_DIR/$ZIP_NAME"
shasum -a 256 "$DIST_DIR/$ZIP_NAME" > "$DIST_DIR/$ZIP_NAME.sha256"

echo "Built: $BUILD_DIR/$APP_NAME"
echo "Archive: $DIST_DIR/$ZIP_NAME"
