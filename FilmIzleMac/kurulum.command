#!/bin/bash
set -e
trap 'echo ""; echo "HATA: Kurulum basarisiz oldu. Yukaridaki hata mesajini paylas."; read -r -p "Kapatmak icin Enter bas..."' ERR

echo "=================================================="
echo "  FilmIzle (macOS Ozel Oynatici) Kurulumu"
echo "  Sadece macOS'un kendi video motorunu kullanir."
echo "  VLC / IINA / Homebrew / Python GEREKMEZ."
echo "=================================================="
echo ""

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"
xattr -dr com.apple.quarantine "$SCRIPT_DIR" 2>/dev/null || true
xattr -cr "$SCRIPT_DIR" 2>/dev/null || true
APP_PATH="$HOME/Desktop/FilmIzle.app"

if ! command -v swiftc >/dev/null 2>&1; then
    echo "[1/2] Apple Xcode Command Line Tools kuruluyor..."
    xcode-select --install || true
    echo ""
    echo "Acilan pencerede kurulumu tamamla, bittiginde bu scripti tekrar calistir."
    exit 1
fi
echo "[1/2] swiftc hazir."

SDK_ARGS=()
OS_VER="$(sw_vers -productVersion 2>/dev/null || true)"
if [[ "$OS_VER" == 11.* ]]; then
    for cand in /Library/Developer/CommandLineTools/SDKs/MacOSX11*.sdk /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX11*.sdk; do
        if [ -d "$cand" ]; then
            SDK_ARGS=(-sdk "$cand")
            echo "      Big Sur uyumlu SDK secildi: $cand"
            break
        fi
    done
fi

echo "[2/2] FilmIzle.app derleniyor..."
rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS"
mkdir -p "$APP_PATH/Contents/Resources"

if [ -f "$SCRIPT_DIR/AppIcon.png" ] && command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
    ICONSET_DIR="$SCRIPT_DIR/.AppIcon.iconset"
    rm -rf "$ICONSET_DIR"
    mkdir -p "$ICONSET_DIR"
    sips -z 16 16     "$SCRIPT_DIR/AppIcon.png" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null 2>&1 || true
    sips -z 32 32     "$SCRIPT_DIR/AppIcon.png" --out "$ICONSET_DIR/icon_16x16@2x.png" >/dev/null 2>&1 || true
    sips -z 32 32     "$SCRIPT_DIR/AppIcon.png" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null 2>&1 || true
    sips -z 64 64     "$SCRIPT_DIR/AppIcon.png" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null 2>&1 || true
    sips -z 128 128   "$SCRIPT_DIR/AppIcon.png" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null 2>&1 || true
    sips -z 256 256   "$SCRIPT_DIR/AppIcon.png" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null 2>&1 || true
    sips -z 256 256   "$SCRIPT_DIR/AppIcon.png" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null 2>&1 || true
    sips -z 512 512   "$SCRIPT_DIR/AppIcon.png" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null 2>&1 || true
    sips -z 512 512   "$SCRIPT_DIR/AppIcon.png" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null 2>&1 || true
    cp "$SCRIPT_DIR/AppIcon.png" "$ICONSET_DIR/icon_512x512@2x.png" 2>/dev/null || true
    iconutil -c icns "$ICONSET_DIR" -o "$APP_PATH/Contents/Resources/AppIcon.icns" 2>/dev/null || true
    rm -rf "$ICONSET_DIR"
fi

cat > "$APP_PATH/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>FilmIzle</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.filmizle</string>
    <key>CFBundleName</key>
    <string>FilmIzle</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>10.15</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

echo -n "APPL????" > "$APP_PATH/Contents/PkgInfo"

swiftc "${SDK_ARGS[@]}" "$SCRIPT_DIR/FilmIzle.swift" \
    -O \
    -o "$APP_PATH/Contents/MacOS/FilmIzle" \
    -framework Cocoa \
    -framework WebKit \
    -framework AVFoundation \
    -framework QuartzCore

chmod +x "$APP_PATH/Contents/MacOS/FilmIzle"
xattr -dr com.apple.quarantine "$APP_PATH" 2>/dev/null || true
xattr -cr "$APP_PATH" 2>/dev/null || true
codesign --force --sign - "$APP_PATH/Contents/MacOS/FilmIzle" 2>/dev/null || true
codesign --force --deep --sign - "$APP_PATH" 2>/dev/null || true
xattr -dr com.apple.quarantine "$APP_PATH" 2>/dev/null || true
xattr -cr "$APP_PATH" 2>/dev/null || true
touch "$APP_PATH"

echo ""
echo "=================================================="
echo "  Kurulum tamamlandi!"
echo "  Masaustunde 'FilmIzle.app' olusturuldu."
echo "=================================================="
open "$APP_PATH" 2>/dev/null || true
