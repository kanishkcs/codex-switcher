#!/usr/bin/env bash
set -euo pipefail

LABEL="io.github.codex-switcher"
PLIST="$HOME/Library/LaunchAgents/${LABEL}.plist"

echo "==> Stopping Codex Switcher..."
pkill -x CodexSwitcher >/dev/null 2>&1 || true
launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
rm -f "$PLIST"

for dir in "/Applications" "$HOME/Applications"; do
  if [ -d "$dir/Codex Switcher.app" ]; then
    echo "==> Removing $dir/Codex Switcher.app..."
    rm -rf "$dir/Codex Switcher.app"
  fi
done

echo "Uninstalled Codex Switcher app and LaunchAgent."
echo "Your ~/.codex/auth.json and ~/.codex/switcher/ profiles were left untouched."
echo "To remove saved switcher profiles too, run: rm -rf ~/.codex/switcher"
