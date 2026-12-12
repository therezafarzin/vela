#!/bin/bash
# Creates a versioned, verified backup of the installed app + its preferences. Never modifies the installed app.
set -euo pipefail
APP="/Applications/Mac Thermal Monitor.app"; BID="com.macthermalmonitor.app"
[ -d "$APP" ] || { echo "No installed app at $APP"; exit 1; }
VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo unknown)"
DEST="$HOME/Library/Application Support/MacThermalMonitor-Backups/v${VER}-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$DEST"
ditto "$APP" "$DEST/Mac Thermal Monitor.app"
defaults export "$BID" "$DEST/preferences.plist" 2>/dev/null || echo "(no preferences domain found)"
cp "$HOME/Library/Preferences/$BID.plist" "$DEST/Preferences-file.plist" 2>/dev/null || true
defaults read "$BID" > "$DEST/preferences-dump.txt" 2>/dev/null || true
codesign --verify --deep --strict "$DEST/Mac Thermal Monitor.app" && echo "backup signature OK" || echo "WARNING: backup signature check failed (original may be unsigned)"
diff -rq "$APP" "$DEST/Mac Thermal Monitor.app" && echo "backup is identical to the installed app"
echo "$DEST" > "$HOME/Library/Application Support/MacThermalMonitor-Backups/LATEST"
echo "✅ Backup: $DEST"
