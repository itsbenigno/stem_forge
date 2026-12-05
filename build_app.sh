#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="StemForge"
BUILD_DIR="$ROOT_DIR/StemForgeApp"
APP_BUNDLE="$ROOT_DIR/$APP_NAME.app"
SCRATCH_DIR="/tmp/stemforge_build"

echo "🔨 Building $APP_NAME (Release)…"
rm -rf "$SCRATCH_DIR"
cd "$BUILD_DIR"
CLANG_MODULE_CACHE_PATH=/tmp/clang_cache TMPDIR=/tmp swift build -c release --disable-sandbox --scratch-path "$SCRATCH_DIR"

BIN_PATH="$SCRATCH_DIR/release/$APP_NAME"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "❌ Binary not found at $BIN_PATH"
  exit 1
fi

echo "📦 Packaging ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE" "$ROOT_DIR/IsolatedStems.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources/engine"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$BUILD_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$ROOT_DIR/engine/separate.py" "$APP_BUNDLE/Contents/Resources/engine/separate.py"
cp "$ROOT_DIR/requirements.txt" "$APP_BUNDLE/Contents/Resources/requirements.txt"
rm -rf "$SCRATCH_DIR"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>StemForge</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.stemforge.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>StemForge</string>
    <key>CFBundleDisplayName</key>
    <string>StemForge</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.music</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Audio File</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.mp3</string>
                <string>org.xiph.flac</string>
                <string>com.microsoft.waveform-audio</string>
                <string>public.mpeg-4-audio</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

echo "✅ Done! App bundle created at: $APP_BUNDLE"
echo "   Run with: open \"$APP_BUNDLE\""
