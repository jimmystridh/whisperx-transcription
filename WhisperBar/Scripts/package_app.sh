#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
APP_NAME="WhisperBar"
APP_BUNDLE="$PROJECT_DIR/$APP_NAME.app"

cd "$PROJECT_DIR"

echo "Building release binary..."
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

echo "Creating app bundle..."
rm -rf "$APP_BUNDLE"

# Create bundle structure
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# Create Info.plist
cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>WhisperBar</string>
    <key>CFBundleIdentifier</key>
    <string>com.whisperx.whisperbar</string>
    <key>CFBundleName</key>
    <string>WhisperBar</string>
    <key>CFBundleDisplayName</key>
    <string>WhisperBar</string>
    <key>CFBundleVersion</key>
    <string>1.0.0</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>WhisperBar records your microphone for on-demand and meeting transcription.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>WhisperBar reads your calendar to identify recorded meetings and attach their title, organizer, and invitees to your meeting notes.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>WhisperBar reads your calendar to identify recorded meetings and attach their title, organizer, and invitees to your meeting notes.</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026</string>
</dict>
</plist>
EOF

echo -n "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

SIGNING_IDENTITY="${WHISPERBAR_SIGNING_IDENTITY:-$(
    security find-identity -v -p codesigning 2>/dev/null \
        | awk '/Apple Development|Developer ID Application/ { print $2; exit }'
)}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"

echo "Signing with identity: $SIGNING_IDENTITY"
codesign --force --deep --timestamp=none --sign "$SIGNING_IDENTITY" "$APP_BUNDLE"

echo "App bundle created at: $APP_BUNDLE"
echo ""
echo "To install:"
echo "  cp -r $APP_BUNDLE /Applications/"
echo ""
echo "To run:"
echo "  open $APP_BUNDLE"
