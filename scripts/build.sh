#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/tmp
export TMPDIR="$PWD/.build/tmp" SWIFT_MODULECACHE_PATH="$PWD/.build/modules"
name=$(awk -F'"' '/^let product = / {print $2}' Sources/Search.swift)
app="dist/$name.app"
installed="$HOME/Applications/$name.app"
if [[ ! -d "$installed" ]]; then installed="$HOME/Applications/Finnlight.app"; fi
identifier="app.flightdeck.launcher"
if [[ -f "$installed/Contents/Info.plist" ]]; then
    identifier=$(plutil -extract CFBundleIdentifier raw "$installed/Contents/Info.plist")
fi
[[ "$identifier" =~ ^[A-Za-z0-9.-]+$ ]] || exit 1
mkdir -p "$app/Contents/MacOS"
mkdir -p "$app/Contents/Resources"
cp Sources/controls.py Settings.md "$app/Contents/Resources/"
bash scripts/icon.sh "$app/Contents/Resources"
swiftc -swift-version 5 -O -target "$(uname -m)-apple-macosx26.0" Sources/*.swift -o "$app/Contents/MacOS/$name"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundleDisplayName</key><string>$name</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleIdentifier</key><string>$identifier</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSDesktopFolderUsageDescription</key><string>Show your screenshots and Tray originals.</string>
<key>NSDocumentsFolderUsageDescription</key><string>Find and open files in Documents.</string>
<key>NSDownloadsFolderUsageDescription</key><string>Show downloaded files and AirDrops.</string>
<key>NSCalendarsFullAccessUsageDescription</key><string>Show today’s events and meeting links when you open Calendar.</string>
<key>NSAppleEventsUsageDescription</key><string>Switch tabs and control Spotify or Apple Music when you choose those tools.</string>
<key>NSBluetoothAlwaysUsageDescription</key><string>See and connect your paired audio devices on request.</string>
<key>NSLocationUsageDescription</key><string>Identify nearby Wi-Fi networks when you choose Wi-Fi.</string>
<key>NSLocationWhenInUseUsageDescription</key><string>Identify nearby Wi-Fi networks when you choose Wi-Fi.</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
# A local install should retain its designated requirement between updates.
# Never fall back to ad hoc signing when an installed development identity is missing.
identity="${FLIGHTDECK_SIGNING_IDENTITY:-${FINNLIGHT_SIGNING_IDENTITY:-}}"
if [[ -z "$identity" && -d "$installed" ]]; then
    identity=$(codesign -dv --verbose=2 "$installed" 2>&1 | sed -n 's/^Authority=\(Apple Development: .*\)$/\1/p')
fi
codesign --force --timestamp=none --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
