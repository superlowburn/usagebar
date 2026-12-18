#!/bin/bash
# Builds UsageBar.app from source with one command.
#   ./build.sh            -> dist/UsageBar.app
#   ./build.sh --install  -> also copies it to ~/Applications and launches it
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="UsageBar"
CONFIG="release"
DIST="dist"
APP="$DIST/$APP_NAME.app"
BUNDLE_ID="dev.usagebar.app"

if [ -z "${SDKROOT:-}" ] && [ ! -d "/Applications/Xcode.app" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
    ACTIVE_SDK_PATH="$(xcrun --show-sdk-path 2>/dev/null || true)"
    RESOLVED_SDK_PATH=""
    if [ -n "$ACTIVE_SDK_PATH" ]; then
        RESOLVED_SDK_PATH="$(cd "$ACTIVE_SDK_PATH" 2>/dev/null && pwd -P || echo "$ACTIVE_SDK_PATH")"
    fi
    case "$ACTIVE_SDK_PATH:$RESOLVED_SDK_PATH" in
        *MacOSX27*)
            export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
            ;;
    esac
fi

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG" --product UsageBar

BIN=".build/$CONFIG/UsageBar"
[ -x "$BIN" ] || { echo "error: $BIN not found"; exit 1; }

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
cp -R GeminiCompanion "$APP/Contents/Resources/"

# SwiftPM resource bundle (holds pricing.json)
for bundle in ".build/$CONFIG"/*.bundle; do
    [ -e "$bundle" ] || continue
    cp -R "$bundle" "$APP/Contents/Resources/"
done
# Also put pricing.json at the top of Resources so it is easy to find and edit.
cp "Sources/UsageBarCore/Resources/pricing.json" "$APP/Contents/Resources/pricing.json"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>UsageBar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.6.5</string>
    <key>CFBundleVersion</key><string>18</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>Copyright © 2026 SuperLowBurn</string>
</dict>
</plist>
PLIST

echo "==> ad-hoc codesign"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || {
    echo "warning: ad-hoc codesign failed; app may still run locally"
}
codesign --verify --deep --strict "$APP" >/dev/null 2>&1 && echo "    signature OK"

echo "built $APP"

if [ "${1:-}" = "--zip" ] || [ "${2:-}" = "--zip" ]; then
    ZIP="$DIST/${APP_NAME}.app.zip"
    SHA="$ZIP.sha256"
    rm -f "$ZIP" "$SHA"
    ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
    (cd "$DIST" && shasum -a 256 "${APP_NAME}.app.zip" > "${APP_NAME}.app.zip.sha256")
    echo "packaged $ZIP (+ $SHA)"
fi

if [ "${1:-}" = "--install" ] || [ "${2:-}" = "--install" ]; then
    DEST="$HOME/Applications"
    mkdir -p "$DEST"
    echo "==> installing to $DEST/$APP_NAME.app"
    rm -rf "$DEST/$APP_NAME.app"
    cp -R "$APP" "$DEST/$APP_NAME.app"
    echo "==> launching"
    open "$DEST/$APP_NAME.app"
fi
