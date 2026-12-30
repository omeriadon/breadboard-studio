#!/bin/bash
# Builds "build/Breadboard Studio.app" from the SwiftPM release binary.
# Override the toolchain with DEVELOPER_DIR=/path/to/Xcode.app/Contents/Developer.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode 27.3 rc.app/Contents/Developer}"
ACTOOL="$DEVELOPER_DIR/usr/bin/actool"

# Absolute: actool may resolve relative paths against another process's directory.
APP="$ROOT/build/Breadboard Studio.app"
CONTENTS="$APP/Contents"
RESOURCES="$CONTENTS/Resources"
PLIST="$CONTENTS/Info.plist"
ICON_PLIST="/tmp/breadboard-icon-plist.plist"

swift build -c release

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$RESOURCES"
BIN="$(swift build -c release --show-bin-path)"
cp "$BIN/BreadboardStudio" "$CONTENTS/MacOS/BreadboardStudio"
cp "$BIN/BreadboardStudioMCP" "$CONTENTS/MacOS/BreadboardStudioMCP"

# SFGiant is a dynamic framework, and its baked symbols live in a resource bundle
# that Bundle.module looks up in Contents/Resources. Without either, the app dies.
mkdir -p "$CONTENTS/Frameworks"
ditto "$BIN/SFGiant.framework" "$CONTENTS/Frameworks/SFGiant.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$CONTENTS/MacOS/BreadboardStudio"
ditto "$BIN/BreadboardStudio_BreadboardStudioApp.bundle" "$RESOURCES/BreadboardStudio_BreadboardStudioApp.bundle"

mkdir -p "$RESOURCES/Symbols"
cp "$ROOT"/Assets/Symbols/*.pdf "$RESOURCES/Symbols/"

# Compile the Liquid Glass Icon Composer bundle (Assets.car + .icns).
rm -f "$ICON_PLIST"
"$ACTOOL" --compile "$RESOURCES" \
    --app-icon BreadboardStudio \
    --accent-color AccentColor \
    --platform macosx \
    --minimum-deployment-target 27.0 \
    --output-partial-info-plist "$ICON_PLIST" \
    --errors --warnings \
    "$ROOT/Assets/BreadboardStudio.icon" \
    "$ROOT/Assets/Accent.xcassets"

[[ -f "$RESOURCES/Assets.car" ]] || { echo "error: actool produced no Assets.car" >&2; exit 1; }
# actool's .icns stops at 256px, so render
# the .icon with ictool and rebuild every static copy from it: the bundle .icns
# (Dock, Finder, Welcome window), Assets/AppIcon.icns and the README PNG.
ICTOOL="$DEVELOPER_DIR/../Applications/Icon Composer.app/Contents/Executables/ictool"
ICON_TMP="$(mktemp -d)"
ICONSET="$ICON_TMP/AppIcon.iconset"
mkdir "$ICONSET"
# ictool renders full bleed; macOS icons sit at 824px on a transparent 1024px canvas.
"$ICTOOL" "$ROOT/Assets/BreadboardStudio.icon" --export-image \
    --output-file "$ICON_TMP/render.png" \
    --platform macOS --rendition Default --width 824 --height 824 --scale 1
sips -p 1024 1024 "$ICON_TMP/render.png" --out "$ROOT/Assets/AppIcon-1024.png" >/dev/null
for size in 16 32 128 256 512; do
    sips -z $size $size "$ROOT/Assets/AppIcon-1024.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) "$ROOT/Assets/AppIcon-1024.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$ROOT/Assets/AppIcon.icns"
cp "$ROOT/Assets/AppIcon.icns" "$RESOURCES/BreadboardStudio.icns"
rm -rf "$ICON_TMP"

cat > "$PLIST" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Breadboard Studio</string>
    <key>CFBundleDisplayName</key><string>Breadboard Studio</string>
    <key>CFBundleExecutable</key><string>BreadboardStudio</string>
    <key>CFBundleIdentifier</key><string>com.breadboardstudio.app</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key><string>27.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAccentColorName</key><string>AccentColor</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Breadboard Studio Circuit</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Owner</string>
            <key>LSItemContentTypes</key>
            <array><string>com.breadboardstudio.document</string></array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>com.breadboardstudio.document</string>
            <key>UTTypeDescription</key><string>Breadboard Studio Circuit</string>
            <key>UTTypeConformsTo</key>
            <array><string>public.json</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array><string>breadboard</string></array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST

# Icon keys emitted by actool (CFBundleIconName, CFBundleIconFile).
/usr/libexec/PlistBuddy -c "Merge $ICON_PLIST" "$PLIST"
for key in CFBundleIconName CFBundleIconFile; do
    /usr/libexec/PlistBuddy -c "Print :$key" "$PLIST" >/dev/null 2>&1 ||
        /usr/libexec/PlistBuddy -c "Add :$key string BreadboardStudio" "$PLIST"
done
plutil -lint "$PLIST"

codesign --force --sign - "$CONTENTS/MacOS/BreadboardStudioMCP"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "Built $APP"
