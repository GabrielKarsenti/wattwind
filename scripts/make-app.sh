#!/bin/bash
# Builds a self-contained Wattwind.app bundle with both GUI and CLI inside.
# Optional flag: --install copies the bundle to /Applications and offers to start.
#
# Usage:
#   ./scripts/make-app.sh             # build into ./build/Wattwind.app
#   ./scripts/make-app.sh --install   # also copy to /Applications and open
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

INSTALL_TO_APPLICATIONS=0
for arg in "$@"; do
    case "$arg" in
        --install) INSTALL_TO_APPLICATIONS=1 ;;
    esac
done

echo "Building release..."
# Use the macOS 26.5 SDK where it is installed, otherwise the default one.
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
if [ -d "$SDK" ]; then SDK_ARGS=(--sdk "$SDK"); else SDK_ARGS=(--sdk "$(xcrun --show-sdk-path)"); fi
swift build --build-system native "${SDK_ARGS[@]}" -c release --arch arm64

APP_DIR="$ROOT/build/Wattwind.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp .build/release/wattwind-gui "$APP_DIR/Contents/MacOS/Wattwind"
cp .build/release/wattwind     "$APP_DIR/Contents/Resources/wattwind"
# Fan control: installed later, only from the app and only with an administrator's password.
cp .build/release/wattwind-fan-helper "$APP_DIR/Contents/Resources/wattwind-fan-helper"
cp assets/local.wattwind.fanhelper.plist "$APP_DIR/Contents/Resources/"

# App icon
if [ -f "$ROOT/assets/AppIcon.icns" ]; then
    cp "$ROOT/assets/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

# Localizations — copy each .lproj into Contents/Resources/ at top level.
SPM_BUNDLE=$(find .build/arm64-apple-macosx/release -maxdepth 2 -name "*WattwindApp.bundle" -type d | head -1)
if [ -n "$SPM_BUNDLE" ]; then
    for lproj in "$SPM_BUNDLE"/*.lproj; do
        [ -d "$lproj" ] || continue
        name=$(basename "$lproj")
        case "$name" in
            zh-hans.lproj) name="zh-Hans.lproj" ;;
            zh-hant.lproj) name="zh-Hant.lproj" ;;
            pt-br.lproj)   name="pt-BR.lproj" ;;
        esac
        cp -R "$lproj" "$APP_DIR/Contents/Resources/$name"
    done
    echo "Localizations: $(ls "$APP_DIR/Contents/Resources/" | grep -c .lproj)"
fi

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>           <string>Wattwind</string>
    <key>CFBundleDisplayName</key>    <string>Wattwind</string>
    <key>CFBundleIdentifier</key>     <string>local.wattwind</string>
    <key>CFBundleVersion</key>        <string>1</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleExecutable</key>     <string>Wattwind</string>
    <key>CFBundleIconFile</key>       <string>AppIcon</string>
    <key>CFBundlePackageType</key>    <string>APPL</string>
    <key>LSMinimumSystemVersion</key> <string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>tr</string>
        <string>zh-Hans</string>
        <string>es</string>
        <string>de</string>
        <string>fr</string>
        <string>ja</string>
        <string>pt-BR</string>
    </array>
</dict>
</plist>
PLIST

# Signs a clean copy outside Documents, where macOS keeps adding file attributes
# that codesign refuses.
sign_app() {
    xattr -cr "$1"
    codesign --force --sign - --deep "$1" 2>/dev/null
    codesign --verify "$1"
}
SIGN_DIR=$(mktemp -d)
trap 'rm -rf "$SIGN_DIR"' EXIT
ditto --noextattr --norsrc "$APP_DIR" "$SIGN_DIR/Wattwind.app"
sign_app "$SIGN_DIR/Wattwind.app"

echo "Bundle: $APP_DIR"

if [[ "$INSTALL_TO_APPLICATIONS" -eq 1 ]]; then
    DEST="/Applications/Wattwind.app"
    echo
    echo "Installing to $DEST ..."
    /bin/launchctl bootout "gui/$(id -u)" "$HOME/Library/LaunchAgents/local.wattwind.collector.plist" 2>/dev/null || true
    rm -rf "$DEST"
    ditto "$SIGN_DIR/Wattwind.app" "$DEST"
    codesign --verify "$DEST"
    echo "Done. Launching..."
    open "$DEST"
else
    echo
    echo "To install to /Applications: ./scripts/make-app.sh --install"
fi
