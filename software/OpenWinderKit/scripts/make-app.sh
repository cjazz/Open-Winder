#!/bin/sh
# Builds "Open Winder.app" into .build/ so it can be opened like any Mac app.
# Unsigned and not sandboxed: for local use.
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product OpenWinderApp
APP=".build/Open Winder.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/OpenWinderApp" "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>OpenWinderApp</string>
  <key>CFBundleIdentifier</key><string>local.openwinder.app</string>
  <key>CFBundleName</key><string>Open Winder</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
echo "Built $PWD/$APP"
