#!/bin/bash
# Restores the most recent backup made by backup_v4.sh (app + preferences).
set -euo pipefail
B="$(cat "$HOME/Library/Application Support/MacThermalMonitor-Backups/LATEST")"
[ -d "$B/Mac Thermal Monitor.app" ] || { echo "No backup found at $B"; exit 1; }
osascript -e 'tell application "Mac Thermal Monitor" to quit' 2>/dev/null || true; sleep 1
rm -rf "/Applications/Mac Thermal Monitor.app"
ditto "$B/Mac Thermal Monitor.app" "/Applications/Mac Thermal Monitor.app"
[ -f "$B/preferences.plist" ] && defaults import com.macthermalmonitor.app "$B/preferences.plist" || true
echo "✅ Restored from $B"
