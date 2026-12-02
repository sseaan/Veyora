#!/bin/bash
# Builds Veyora.app from the SwiftPM executable.
#
# Xcode is only used as the SDK provider; no .xcodeproj is required.
set -euo pipefail

cd "$(dirname "$0")/.."

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
CONFIGURATION="${CONFIGURATION:-release}"
APP_NAME="Veyora"
BUNDLE_ID="dev.veyora.app"
VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"

swift build -c "$CONFIGURATION" --product "$APP_NAME"
BIN_PATH="$(swift build -c "$CONFIGURATION" --product "$APP_NAME" --show-bin-path)/$APP_NAME"

APP_DIR="build/$APP_NAME.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/$APP_NAME"

# Ships the dock/Finder icon. Regenerate with ./Scripts/make-icon.sh if the
# artwork in docs/images changes.
if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
else
    echo "warning: Resources/AppIcon.icns missing; the app will use the generic icon" >&2
fi

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon.icns</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
    <key>NSHumanReadableCopyright</key><string>Personal game record app</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>连接你在局域网内自部署的 Veyora 同步服务。</string>
</dict>
</plist>
PLIST

# Ad-hoc signature keeps the Keychain identity stable between launches.
codesign --force --sign - --timestamp=none "$APP_DIR" >/dev/null 2>&1 || {
    echo "warning: ad-hoc code signing failed; Keychain access may prompt" >&2
}

echo "built $APP_DIR"
echo "run: open $APP_DIR"
