#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

BIN_NAME="AppBasket"
DISPLAY_NAME="App Basket"
BUNDLE_ID="com.appbasket.app"
VERSION="1.2.0"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"
BUILD_DIR="$PROJECT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$DISPLAY_NAME.app"

# Build inside a hidden staging directory first so Finder / LaunchServices never indexes a half-built .app
STAGING_ROOT="$BUILD_DIR/.staging_$$"
STAGING_APP="$STAGING_ROOT/$DISPLAY_NAME.app"
CONTENTS_DIR="$STAGING_APP/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

trap 'rm -rf "$STAGING_ROOT"' EXIT

echo "🔨 1/5 Compiling $BIN_NAME (Release)..."
swift build --disable-sandbox -c release

BIN_PATH="$(swift build --disable-sandbox -c release --show-bin-path)/$BIN_NAME"
if [ ! -f "$BIN_PATH" ]; then
    echo "❌ Binary not found at $BIN_PATH"
    exit 1
fi

echo "🎨 2/5 Generating AppIcon.icns..."
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
swift scripts/generate_icon.swift "$RESOURCES_DIR/AppIcon.icns" "$BUILD_DIR/AppIcon_preview.png"

echo "📦 3/5 Assembling $DISPLAY_NAME.app (atomic staging)..."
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
    <string>AppIcon</string>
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
    <string>$BUILD_NUMBER</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
EOF

DEFAULT_CERT="AppBasket Dev"
SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"

if [ -z "$SIGN_IDENTITY" ]; then
    AVAILABLE_CERTS="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if echo "$AVAILABLE_CERTS" | grep -Fq "\"$DEFAULT_CERT\""; then
        SIGN_IDENTITY="$DEFAULT_CERT"
    elif echo "$AVAILABLE_CERTS" | grep -Fq "Developer ID Application"; then
        SIGN_IDENTITY="$(echo "$AVAILABLE_CERTS" | awk -F'"' '/Developer ID Application/{print $2; exit}')"
    fi
fi

if [ -n "$SIGN_IDENTITY" ]; then
    echo "🔏 4/5 Signing app with certificate: $SIGN_IDENTITY..."
    if ! codesign --force --deep --sign "$SIGN_IDENTITY" "$STAGING_APP"; then
        echo "   ⚠️ Certificate signing failed; falling back to ad-hoc signing..."
        codesign --force --deep --sign - "$STAGING_APP"
    fi
else
    echo "🔏 4/5 Signing app (ad-hoc — '$DEFAULT_CERT' not accessible in this shell)..."
    codesign --force --deep --sign - "$STAGING_APP"
fi

# Atomically publish the completed & signed bundle to build/
rm -rf "$BUILD_DIR/PinchPad.app" "$BUILD_DIR/PinchPad.zip" "$BUILD_DIR/AppBasket.app" "$BUILD_DIR/AppIcon.iconset" "$APP_BUNDLE"
mv "$STAGING_APP" "$APP_BUNDLE"
touch "$APP_BUNDLE"

# Refresh LaunchServices registration if allowed (silently skipped in sandboxed shells)
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "🗜️ 5/5 Creating DMG installer package..."
DMG_PATH="$BUILD_DIR/$BIN_NAME.dmg"
rm -f "$BUILD_DIR/$BIN_NAME.zip" "$DMG_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$BUILD_DIR/$BIN_NAME.zip"

DMG_STAGING="$STAGING_ROOT/dmg_staging"
mkdir -p "$DMG_STAGING/.background"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"
cp "$APP_BUNDLE/Contents/Resources/AppIcon.icns" "$DMG_STAGING/.VolumeIcon.icns"

# Generate custom Retina DMG installer background + fallback .DS_Store layout
swift scripts/generate_dmg_bg.swift "$DMG_STAGING/.background/background.png" "$BUILD_DIR/dmg_bg_preview.png"
python3 "$PROJECT_DIR/scripts/make_ds_store.py" "$DMG_STAGING/.DS_Store" "$DISPLAY_NAME" "$DISPLAY_NAME.app"

RW_DMG="$STAGING_ROOT/rw.dmg"
# Detach any previously mounted App Basket volumes so mount path is clean
for vol in /Volumes/"$DISPLAY_NAME"*; do
    [ -d "$vol" ] && hdiutil detach "$vol" -force >/dev/null 2>&1 || true
done

if hdiutil create -volname "$DISPLAY_NAME" -srcfolder "$DMG_STAGING" -ov -format UDRW -fs HFS+ "$RW_DMG" >/dev/null 2>&1; then
    MOUNT_OUTPUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" 2>/dev/null || true)"
    MOUNT_POINT="$(echo "$MOUNT_OUTPUT" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')"
    if [ -n "$MOUNT_POINT" ] && [ -d "$MOUNT_POINT" ]; then
        osascript <<APPLESCRIPT >/dev/null 2>&1 || true
tell application "Finder"
    tell disk "$DISPLAY_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set pathbar visible of container window to false
        set sidebar width of container window to 0
        set the bounds of container window to {200, 140, 860, 580}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 128
        set text size of viewOptions to 13
        set background picture of viewOptions to POSIX file "$MOUNT_POINT/.background/background.png"
        set position of item "$DISPLAY_NAME.app" of container window to {205, 196}
        set position of item "Applications" of container window to {455, 196}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
        sync
        hdiutil detach "$MOUNT_POINT" -force >/dev/null 2>&1 || hdiutil detach "$MOUNT_POINT" >/dev/null 2>&1 || true
    fi
    hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" >/dev/null 2>&1
    echo "   ✅ Native DMG created via hdiutil + Finder background"
else
    python3 "$PROJECT_DIR/scripts/make_dmg.py" "$DMG_STAGING" "$DMG_PATH" "$DISPLAY_NAME"
fi

echo "✅ Done!"
echo "   DMG: $DMG_PATH"
echo "   App: $APP_BUNDLE"
echo "   ZIP: $BUILD_DIR/$BIN_NAME.zip"
