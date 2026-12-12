#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
dest="../Vela.app"
bin=.build/out/Products/Release
mkdir -p "$dest/Contents/MacOS" "$dest/Contents/Resources"
cp "$bin/MacThermalMonitor" "$dest/Contents/MacOS/"
cp Packaging/Info.plist "$dest/Contents/"
cp -R "$bin/"*.bundle Sources/MacThermalMonitor/Resources/*.lproj "$dest/Contents/Resources/"
cp Packaging/AppIcon.icns "$dest/Contents/Resources/"
codesign --force --deep --options runtime --sign - "$dest"
codesign --verify --deep --strict "$dest"
lipo -archs "$dest/Contents/MacOS/MacThermalMonitor"
