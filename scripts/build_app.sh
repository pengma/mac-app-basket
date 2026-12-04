#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

BIN_NAME="AppBasket"
DISPLAY_NAME="App Basket"
BUNDLE_ID="com.appbasket.app"
VERSION="1.0.0"
BUILD_DIR="$PROJECT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$DISPLAY_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "🔨 1/5 Compiling $BIN_NAME (Release)..."
swift build --disable-sandbox -c release

BIN_PATH="$(swift build --disable-sandbox -c release --show-bin-path)/$BIN_NAME"
if [ ! -f "$BIN_PATH" ]; then
    echo "❌ Binary not found at $BIN_PATH"
    exit 1
fi

echo "🎨 2/5 Generating AppIcon.icns..."
rm -rf "$BUILD_DIR/PinchPad.app" "$BUILD_DIR/PinchPad.zip" "$BUILD_DIR/AppBasket.app" "$BUILD_DIR/AppIcon.iconset" "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
swift scripts/generate_icon.swift "$RESOURCES_DIR/AppIcon.icns"

echo "📦 3/5 Assembling $DISPLAY_NAME.app..."
cp "$BIN_PATH" "$MACOS_DIR/$BIN_NAME"
chmod +x "$MACOS_DIR/$BIN_NAME"

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh_CN</string>
        <string>en</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>$BIN_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon.icns</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
EOF

echo "🔏 4/5 Signing app (ad-hoc)..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "🗜️ 5/5 Creating shareable package..."
rm -f "$BUILD_DIR/$BIN_NAME.zip" "$BUILD_DIR/$BIN_NAME.dmg"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$BUILD_DIR/$BIN_NAME.zip"

DMG_STAGING="$BUILD_DIR/dmg_staging"
rm -rf "$DMG_STAGING"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"
if hdiutil create -volname "$DISPLAY_NAME" -srcfolder "$DMG_STAGING" -ov -format UDZO "$BUILD_DIR/$BIN_NAME.dmg" >/dev/null 2>&1; then
    echo "   DMG: $BUILD_DIR/$BIN_NAME.dmg"
else
    echo "   ℹ️ DMG skipped in sandboxed shell (run ./scripts/build_app.sh in Terminal for .dmg; $BIN_NAME.zip is ready!)"
fi
rm -rf "$DMG_STAGING"

echo "✅ Done!"
echo "   App: $APP_BUNDLE"
echo "   ZIP: $BUILD_DIR/$BIN_NAME.zip"
