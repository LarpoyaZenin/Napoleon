#!/bin/zsh
# Builds the Napoleon.app bundle (ARM64 release) from the SwiftPM package.
# Usage: Scripts/build_app.sh [--debug]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="release"
if [[ "${1:-}" == "--debug" ]]; then CONFIG="debug"; fi

echo "▶ Building Napoleon ($CONFIG, arm64)…"
swift build -c "$CONFIG" --arch arm64

BIN=".build/out/Products/$CONFIG/Napoleon"          # Xcode-style SwiftPM output
[[ -f "$BIN" ]] || BIN=".build/arm64-apple-macosx/$CONFIG/Napoleon"  # classic SwiftPM output
[[ -f "$BIN" ]] || BIN=".build/$CONFIG/Napoleon"
[[ -f "$BIN" ]] || { echo "✗ Binary not found"; exit 1; }

APP="build/Napoleon.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "▶ Assembling bundle…"
cp "$BIN" "$APP/Contents/MacOS/Napoleon"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Napoleon</string>
    <key>CFBundleDisplayName</key>
    <string>Napoleon</string>
    <key>CFBundleIdentifier</key>
    <string>com.sanketh.napoleon</string>
    <key>CFBundleExecutable</key>
    <string>Napoleon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Napoleon reads the game folder you select to identify installed titles. It never modifies game files.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Napoleon reads game folders on the Desktop to identify installed titles. It never modifies game files.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>Napoleon checks Download folders only while looking for an installed VIctory runtime.</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
PLIST

echo "▶ Ad-hoc signing…"
codesign --force --sign - "$APP" >/dev/null

echo "✓ Built $APP"
