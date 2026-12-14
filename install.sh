#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="Codex Switcher.app"
INSTALL_DIR="/Applications"

if [ ! -w "$INSTALL_DIR" ]; then
  INSTALL_DIR="$HOME/Applications"
  mkdir -p "$INSTALL_DIR"
fi

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Error: Swift compiler (swiftc) not found."
  echo "Install macOS Command Line Tools with: xcode-select --install"
  exit 1
fi

echo "==> Compiling Codex Switcher..."
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

mkdir -p "$BUILD_DIR/$APP_NAME/Contents/MacOS" "$BUILD_DIR/$APP_NAME/Contents/Resources"
swiftc -O -framework Cocoa \
  "$SCRIPT_DIR/src/CodexSwitcher.swift" \
  -o "$BUILD_DIR/$APP_NAME/Contents/MacOS/CodexSwitcher"
chmod 755 "$BUILD_DIR/$APP_NAME/Contents/MacOS/CodexSwitcher"
cp "$SCRIPT_DIR/resources/Info.plist" "$BUILD_DIR/$APP_NAME/Contents/Info.plist"

codesign --force --deep --sign - "$BUILD_DIR/$APP_NAME" >/dev/null 2>&1 || true

echo "==> Stopping existing Codex Switcher (if running)..."
pkill -x CodexSwitcher >/dev/null 2>&1 || true
sleep 0.3

echo "==> Installing to $INSTALL_DIR/$APP_NAME..."
rm -rf "$INSTALL_DIR/$APP_NAME"
cp -R "$BUILD_DIR/$APP_NAME" "$INSTALL_DIR/$APP_NAME"

echo "==> Launching Codex Switcher..."
open "$INSTALL_DIR/$APP_NAME"

echo "Done! Look for 'Acc 1' in your macOS menu bar."
echo "Tip: Enable 'Launch at Login' from 'Accounts & Settings' in the menu bar."
