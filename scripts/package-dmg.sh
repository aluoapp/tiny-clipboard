#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Config/Info.plist")}"
ARCH="$(uname -m)"
APP_BUNDLE="$ROOT_DIR/dist/direct/Clipo.app"
OUT_DIR="$ROOT_DIR/dist/release"

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "==> Building Clipo.app (direct / release) first..."
    "$ROOT_DIR/scripts/bundle.sh" direct release
fi

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

ZIP_NAME="Clipo-v${VERSION}-${ARCH}.zip"
DMG_NAME="Clipo-v${VERSION}-${ARCH}.dmg"
ZIP_PATH="$OUT_DIR/$ZIP_NAME"
DMG_PATH="$OUT_DIR/$DMG_NAME"

echo "==> Creating ZIP archive: $ZIP_NAME..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> Creating drag-to-Applications DMG: $DMG_NAME..."
STAGE_DIR="$ROOT_DIR/build/dmg-stage"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
cp -R "$APP_BUNDLE" "$STAGE_DIR/Clipo.app"
ln -s /Applications "$STAGE_DIR/Applications"

hdiutil create \
    -volname "Clipo v${VERSION}" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

rm -rf "$STAGE_DIR"

echo "==> Generating SHA256SUMS.txt..."
(
    cd "$OUT_DIR"
    shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt
)

echo "==> Release artifacts ready in $OUT_DIR:"
ls -lh "$OUT_DIR"
cat "$OUT_DIR/SHA256SUMS.txt"
