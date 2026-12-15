#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-direct}" # direct | appstore
CONFIG="${2:-release}" # debug | release
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Clipo"
BUILD_OUT="$ROOT_DIR/dist/$MODE"
APP_BUNDLE="$BUILD_OUT/$APP_NAME.app"

echo "==> Building $APP_NAME ($MODE / $CONFIG)..."

SWIFT_FLAGS=()
ENTITLEMENTS="$ROOT_DIR/Config/TinyClipboard-Direct.entitlements"

if [[ "$MODE" == "appstore" ]]; then
    SWIFT_FLAGS+=("-Xswiftc" "-DAPP_STORE")
    ENTITLEMENTS="$ROOT_DIR/Config/TinyClipboard-AppStore.entitlements"
fi

cd "$ROOT_DIR"
swift build -c "$CONFIG" ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"}
BIN_DIR="$(swift build -c "$CONFIG" ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"} --show-bin-path)"
EXECUTABLE="$BIN_DIR/$APP_NAME"

if [[ ! -f "$EXECUTABLE" ]]; then
    echo "Error: compiled binary not found at $EXECUTABLE" >&2
    exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/Config/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

# Generate AppIcon.icns, in-app MascotLogo.png, and transparent template icons whenever source icon changes
ICON_SOURCE="$ROOT_DIR/Resources/AppIconSource.jpg"
ICON_ICNS="$ROOT_DIR/build/AppIcon.icns"
MASCOT_LOGO="$ROOT_DIR/build/MascotLogo.png"
MENUBAR_ICON="$ROOT_DIR/build/MenuBarIcon@2x.png"
SEARCH_ICON="$ROOT_DIR/build/SearchIcon@2x.png"

if [[ ! -f "$ICON_ICNS" || ! -f "$MASCOT_LOGO" || ! -f "$MENUBAR_ICON" || ! -f "$SEARCH_ICON" || "$ICON_SOURCE" -nt "$ICON_ICNS" ]]; then
    echo "==> Generating Clipo AppIcon.icns, MascotLogo.png, MenuBarIcon@2x.png, and SearchIcon@2x.png..."
    ICONSET_DIR="$ROOT_DIR/build/AppIcon.iconset"
    rm -rf "$ICONSET_DIR"
    mkdir -p "$ICONSET_DIR"
    for spec in \
        "icon_16x16.png:16" \
        "icon_16x16@2x.png:32" \
        "icon_32x32.png:32" \
        "icon_32x32@2x.png:64" \
        "icon_128x128.png:128" \
        "icon_128x128@2x.png:256" \
        "icon_256x256.png:256" \
        "icon_256x256@2x.png:512" \
        "icon_512x512.png:512" \
        "icon_512x512@2x.png:1024"; do
        fname="${spec%%:*}"
        px="${spec##*:}"
        swift "$ROOT_DIR/scripts/generate-icon.swift" "$ICON_SOURCE" "$ICONSET_DIR/$fname" "$px"
    done
    iconutil -c icns "$ICONSET_DIR" -o "$ICON_ICNS"
    cp "$ICONSET_DIR/icon_128x128@2x.png" "$MASCOT_LOGO"
    swift "$ROOT_DIR/scripts/generate-menubar-icon.swift" "$ICON_SOURCE" "$MENUBAR_ICON" 48 38
    swift "$ROOT_DIR/scripts/generate-menubar-icon.swift" "$ICON_SOURCE" "$SEARCH_ICON" 64 52
fi

cp "$ICON_ICNS" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$MASCOT_LOGO" "$APP_BUNDLE/Contents/Resources/MascotLogo.png"
cp "$MENUBAR_ICON" "$APP_BUNDLE/Contents/Resources/MenuBarIcon@2x.png"
cp "$SEARCH_ICON" "$APP_BUNDLE/Contents/Resources/SearchIcon@2x.png"

# Ad-hoc code sign with matching entitlements (or custom identity via CODESIGN_IDENTITY)
IDENTITY="${CODESIGN_IDENTITY:--}"
echo "==> Signing $APP_BUNDLE (identity: $IDENTITY, entitlements: $(basename "$ENTITLEMENTS"))..."
codesign --force --deep --sign "$IDENTITY" --entitlements "$ENTITLEMENTS" "$APP_BUNDLE"

echo "==> Done: $APP_BUNDLE"
du -sh "$APP_BUNDLE"
