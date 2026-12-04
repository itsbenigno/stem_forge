#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="StemForge"
VERSION="1.0.0"
APP_BUNDLE="$ROOT_DIR/$APP_NAME.app"
DMG_NAME="${APP_NAME}-${VERSION}-arm64.dmg"
DMG_PATH="$ROOT_DIR/$DMG_NAME"
STAGING_DIR="/tmp/${APP_NAME}_dmg_staging"

# Build the latest Release .app bundle first
"$ROOT_DIR/build_app.sh"

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "❌ App bundle not found at $APP_BUNDLE"
  exit 1
fi

echo "💿 Creating DMG installer ($DMG_NAME)…"
rm -rf "$STAGING_DIR" "$DMG_PATH"
mkdir -p "$STAGING_DIR"

cp -R "$APP_BUNDLE" "$STAGING_DIR/"
ln -s /Applications "$STAGING_DIR/Applications"

hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_PATH"

rm -rf "$STAGING_DIR"

echo "✅ Done! DMG installer created at: $DMG_PATH"
