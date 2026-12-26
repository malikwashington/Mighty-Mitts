#!/bin/sh
# Builds "build/Mighty Mitts LR.app" with the command line tools; Xcode is not needed.
set -eu
cd "$(dirname "$0")"
app="build/Mighty Mitts LR.app"
# Stamped into the app so an installer can tell whether it is current. Only commits that change the
# app count: macOS may ask for Bluetooth permission again after a rebuild.
source="$(git log -1 --format=%H -- "Mighty Mitts" build.sh)"
git diff --quiet HEAD -- "Mighty Mitts" build.sh || source="$source-modified"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Mighty Mitts LR</string>
<key>CFBundleIdentifier</key><string>local.mighty-mitts-lr</string>
<key>CFBundleName</key><string>Mighty Mitts LR</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>2.2</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.2</string>
<key>LSUIElement</key><true/>
<key>SourceCommit</key><string>$source</string>
<key>NSBluetoothAlwaysUsageDescription</key><string>Reads the battery level of each half of your keyboard.</string>
</dict></plist>
P
clang -fobjc-arc -Wall -Wextra -Wno-unused-parameter -Werror -O2 -mmacosx-version-min=14.2 \
  -framework Cocoa -framework CoreBluetooth -framework UserNotifications \
  "Mighty Mitts/main.m" "Mighty Mitts/AppDelegate.m" -o "$app/Contents/MacOS/Mighty Mitts LR"
codesign --force --sign - --options runtime --entitlements "Mighty Mitts/Mighty_Mitts.entitlements" "$app"
codesign --verify --strict "$app"
