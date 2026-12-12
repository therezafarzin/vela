#!/bin/bash
# Installs build/Mac Thermal Monitor.app into /Applications after backing up the existing version.
# Does not disable Gatekeeper/SIP. Asks before quitting the running app.
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="build/Mac Thermal Monitor.app"; DST="/Applications/Mac Thermal Monitor.app"
[ -d "$SRC" ] || { echo "Build first: scripts/build_app.sh"; exit 1; }
codesign --verify --deep --strict "$SRC"
[ -d "$DST" ] && scripts/backup_v4.sh
if pgrep -x MacThermalMonitor >/dev/null; then
  read -r -p "Mac Thermal Monitor is running. Quit it now? [y/N] " a; [ "$a" = y ] || { echo "Aborted."; exit 1; }
  osascript -e 'tell application "Mac Thermal Monitor" to quit' || true; sleep 2
fi
rm -rf "$DST.new"; ditto "$SRC" "$DST.new"
[ -d "$DST" ] && mv "$DST" "$DST.old-$$"
mv "$DST.new" "$DST"
codesign --verify --deep --strict "$DST" && echo "installed signature OK"
open "$DST"; sleep 4
if pgrep -x MacThermalMonitor >/dev/null; then echo "✅ Installed and running."; rm -rf "$DST.old-$$"
else echo "❌ App did not stay running — rolling back."; scripts/rollback.sh; exit 1; fi
