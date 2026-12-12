#!/bin/bash
# Builds a universal Release .app bundle into build/Mac Thermal Monitor.app
# Env: SIGN_IDENTITY  (default "-" = ad-hoc; use e.g. "Apple Development: Name (TEAMID)" or "Developer ID Application: …")
set -euo pipefail
cd "$(dirname "$0")/.."
APP_NAME="Mac Thermal Monitor"; EXE="MacThermalMonitor"
OUT="build/${APP_NAME}.app"; SIGN_IDENTITY="${SIGN_IDENTITY:--}"

python3 scripts/gen_strings.py            # fails if a UI string lacks a Persian translation
echo "▶ Building (arm64 + x86_64)…"
if swift build -c release --arch arm64 --arch x86_64 >/tmp/mtm_build.log 2>&1; then
  BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
else
  echo "Universal build failed (see /tmp/mtm_build.log); falling back to the host architecture."
  swift build -c release; BIN_DIR="$(swift build -c release --show-bin-path)"
fi

rm -rf "$OUT"; mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN_DIR/$EXE" "$OUT/Contents/MacOS/$EXE"
cp -R "$BIN_DIR/"*.bundle "$OUT/Contents/Resources/" 2>/dev/null || true     # SwiftPM resource bundle (localizations)
cp Packaging/Info.plist "$OUT/Contents/Info.plist"
# Also expose .lproj folders at the top level so the system recognises the localizations.
for l in en fa; do mkdir -p "$OUT/Contents/Resources/$l.lproj"; cp "Sources/MacThermalMonitor/Resources/$l.lproj/Localizable.strings" "$OUT/Contents/Resources/$l.lproj/"; done

echo "▶ Generating icon…"
ICONSET="build/AppIcon.iconset"; rm -rf "$ICONSET"
swift scripts/GenerateIcon.swift "$ICONSET" && iconutil -c icns "$ICONSET" -o "$OUT/Contents/Resources/AppIcon.icns" || echo "(icon generation skipped)"

echo "▶ Signing with identity: $SIGN_IDENTITY"
codesign --force --deep --options runtime --timestamp=none --entitlements Packaging/MacThermalMonitor.entitlements --sign "$SIGN_IDENTITY" "$OUT"
codesign --verify --deep --strict --verbose=2 "$OUT"
echo "▶ Architectures: $(lipo -archs "$OUT/Contents/MacOS/$EXE")"
echo "✅ Built: $OUT"
