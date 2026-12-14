#!/bin/sh
# Builds build/Diskmap.app from the Swift package (release). Local builds are ad hoc signed.
set -eu
cd "$(dirname "$0")"
swift build -c release --product Diskmap
swift build -c release --product diskmap-mcp
app=build/Diskmap.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers"
cp "$(swift build -c release --show-bin-path)/diskmap-mcp" "$app/Contents/Helpers/diskmap-mcp"
codesign --force --sign - "$app/Contents/Helpers/diskmap-mcp"
cp "$(swift build -c release --show-bin-path)/Diskmap" "$app/Contents/MacOS/Diskmap"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.diskmap</string>
  <key>CFBundleName</key><string>diskmap</string>
  <key>CFBundleExecutable</key><string>Diskmap</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
archive=build/Diskmap-1.0-macOS-arm64.zip
ditto -c -k --keepParent "$app" "$archive"
unzip -tq "$archive"
shasum -a 256 "$archive" > "$archive.sha256"
echo "$app"
