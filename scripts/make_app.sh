#!/bin/zsh
# Build HeyCast and assemble a proper macOS .app bundle.
#
# Version: CFBundleShortVersionString comes from `git describe --tags`
# (0.0.0+<short sha> before the first tag), CFBundleVersion from the commit
# count.
# Signing: ad hoc by default. Set SIGN_IDENTITY to a codesigning identity
# from `security find-identity -v -p codesigning` (its name or SHA-1) to sign
# with a stable identity, so privacy grants (Accessibility, Calendar,
# AppleEvents) and Keychain access survive rebuilds.
set -euo pipefail
cd "$(dirname "$0")/.."

# Command Line Tools lack the SwiftUI macro plugins, so a full Xcode is required.
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
    selected="$(xcode-select -p 2>/dev/null || true)"
    if [[ "$selected" == *.app/Contents/Developer ]]; then
        DEVELOPER_DIR="$selected"
    else
        xcode=(/Applications/Xcode*.app(N[1]))
        [[ -n "${xcode:-}" ]] || { echo "error: Xcode not found in /Applications" >&2; exit 1; }
        DEVELOPER_DIR="$xcode/Contents/Developer"
    fi
fi
echo "==> using $DEVELOPER_DIR"
APP_NAME="HeyCast"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"
SHORT_SHA="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
if TAG="$(git describe --tags 2>/dev/null)"; then
    VERSION="${TAG#v}"
else
    VERSION="0.0.0+$SHORT_SHA"
fi
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 0)"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" != "-" ]] && ! security find-identity -v -p codesigning | grep -qF -- "$SIGN_IDENTITY"; then
    echo "error: signing identity '$SIGN_IDENTITY' not found; see: security find-identity -v -p codesigning" >&2
    exit 1
fi
echo "==> version $VERSION ($BUILD_NUMBER)"

echo "==> swift build (release)"
DEVELOPER_DIR="$DEVELOPER_DIR" swift build -c release

echo "==> generating icon"
rm -rf "$BUILD_DIR/AppIcon.iconset"
swift scripts/make_icon.swift "$BUILD_DIR/AppIcon.iconset" >/dev/null
rm -rf "$BUILD_DIR/$APP_NAME.icns"
iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$BUILD_DIR/$APP_NAME.icns"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp ".build/release/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp "$BUILD_DIR/$APP_NAME.icns" "$APP/Contents/Resources/$APP_NAME.icns"

# SPM resource bundle (emoji dataset etc.)
if [ -d ".build/release/${APP_NAME}_${APP_NAME}.bundle" ]; then
    cp -R ".build/release/${APP_NAME}_${APP_NAME}.bundle" "$APP/Contents/Resources/"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>com.heycast.app</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>CFBundleIconFile</key><string>$APP_NAME</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSCalendarsUsageDescription</key>
    <string>HeyCast can show your upcoming calendar events on the empty launcher page.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>HeyCast asks Finder to move protected files to the Trash when you uninstall an app, and asks your browser for the current page URL when you capture a note.</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key><string>com.heycast.app.url</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>heycast</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "==> signing ad hoc (set SIGN_IDENTITY for a stable identity)"
else
    echo "==> signing with $SIGN_IDENTITY"
fi
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict "$APP"

echo "==> done: $APP"
