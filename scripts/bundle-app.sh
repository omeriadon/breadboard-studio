#!/bin/bash
# Builds "build/Breadboard Studio.app" from the SwiftPM release binary.
# Override the toolchain with DEVELOPER_DIR=/path/to/Xcode.app/Contents/Developer.
# Signs with Apple Development and iCloud sync when this Mac has a matching provisioning
# profile, ad hoc otherwise (CI, other Macs). BREADBOARD_ADHOC=1 forces ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode 27.3 rc.app/Contents/Developer}"
ACTOOL="$DEVELOPER_DIR/usr/bin/actool"
SDK_VER="$(xcrun --sdk macosx --show-sdk-version)"

# Read before building, so a checkout without full history fails at once.
VERSION="$(scripts/version.sh marketing)"
BUILD_NUMBER="$(scripts/version.sh build)"

# SwiftPM stamps the deployment target as the SDK version too, which makes macOS run
# the binary in compatibility mode (no Liquid Glass). Restamp it; do this before signing.
stamp_sdk() {
    xcrun vtool -set-build-version macos 14.0 "$SDK_VER" -replace -output "$1" "$1"
}

# Usage: add_sdk_keys <Info.plist>
add_sdk_keys() {
    plutil -replace DTSDKName -string "macosx$SDK_VER" "$1"
    plutil -replace DTPlatformVersion -string "$SDK_VER" "$1"
}

# Usage: add_version_keys <Info.plist>
add_version_keys() {
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$1"
    plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$1"
}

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
stamp_sdk "$CONTENTS/MacOS/BreadboardStudio"
stamp_sdk "$CONTENTS/MacOS/BreadboardStudioMCP"
ditto "$BIN/BreadboardStudio_BreadboardStudioApp.bundle" "$RESOURCES/BreadboardStudio_BreadboardStudioApp.bundle"

mkdir -p "$RESOURCES/Symbols"
cp "$ROOT"/Assets/Symbols/*.pdf "$RESOURCES/Symbols/"

# Compile the Liquid Glass Icon Composer bundle (Assets.car + .icns).
rm -f "$ICON_PLIST"
"$ACTOOL" --compile "$RESOURCES" \
    --app-icon BreadboardStudio \
    --accent-color AccentColor \
    --platform macosx \
    --minimum-deployment-target 14.0 \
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

# Finder document icon for .breadboard files (regenerate: swift scripts/make-document-icon.swift).
cp "$ROOT/Assets/BreadboardDocument.icns" "$RESOURCES/BreadboardDocument.icns"

cat > "$PLIST" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Breadboard Studio</string>
    <key>CFBundleDisplayName</key><string>Breadboard Studio</string>
    <key>CFBundleExecutable</key><string>BreadboardStudio</string>
    <key>CFBundleIdentifier</key><string>com.breadboardstudio.app</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAccentColorName</key><string>AccentColor</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Breadboard Studio finds nearby devices to share your open circuits with them.</string>
    <key>NSBonjourServices</key>
    <array><string>_breadboard-sync._tcp</string></array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Breadboard Studio Circuit</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Owner</string>
            <key>CFBundleTypeIconFile</key><string>BreadboardDocument</string>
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
            <array><string>public.json</string><string>public.data</string></array>
            <key>UTTypeIconFile</key><string>BreadboardDocument</string>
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
add_sdk_keys "$PLIST"
add_version_keys "$PLIST"
plutil -lint "$PLIST"

# Apple signing if possible: see scripts/find-mac-signing.py. To create or renew the profile,
# let Xcode's automatic signing build any macOS app with this bundle ID and the iCloud
# key-value storage capability under team P6PV2R9443.
IDENTITY="-"
PROFILE=""
if [[ "${BREADBOARD_ADHOC:-0}" != 1 ]]; then
    SIGNING="$(python3 -I "$ROOT/scripts/find-mac-signing.py")"
    if [[ -n "$SIGNING" ]]; then
        IDENTITY="${SIGNING%%$'\t'*}"
        PROFILE="${SIGNING#*$'\t'}"
    fi
fi

# Quick Look extensions. Usage: make_appex <SwiftPM product> <extension point> <class> <display name> <id suffix> [extra attribute XML]
make_appex() {
    local name="$1" appex="$CONTENTS/PlugIns/$1.appex"
    mkdir -p "$appex/Contents/MacOS"
    cp "$BIN/$name" "$appex/Contents/MacOS/$name"
    stamp_sdk "$appex/Contents/MacOS/$name"
    cat > "$appex/Contents/Info.plist" <<APPEX
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundleDisplayName</key><string>$4</string>
    <key>CFBundleExecutable</key><string>$name</string>
    <key>CFBundleIdentifier</key><string>com.breadboardstudio.app.$5</string>
    <key>CFBundlePackageType</key><string>XPC!</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionPointIdentifier</key><string>$2</string>
        <key>NSExtensionPrincipalClass</key><string>$3</string>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>QLSupportedContentTypes</key>
            <array><string>com.breadboardstudio.document</string></array>
            ${6:-}
        </dict>
    </dict>
</dict>
</plist>
APPEX
    add_sdk_keys "$appex/Contents/Info.plist"
    add_version_keys "$appex/Contents/Info.plist"
    plutil -lint -s "$appex/Contents/Info.plist"
    codesign --force --sign "$IDENTITY" --entitlements "$ROOT/QuickLookExtension/QuickLook.entitlements" "$appex"
}
make_appex BreadboardQuickLookThumbnail com.apple.quicklook.thumbnail ThumbnailProvider \
    "Breadboard Thumbnails" quicklook-thumbnail
make_appex BreadboardQuickLookPreview com.apple.quicklook.preview PreviewProvider \
    "Breadboard Preview" quicklook-preview "<key>QLIsDataBasedPreview</key><true/>"

# Sign inside out. No --deep when signing: it would strip the extensions' sandbox entitlements.
# Restricted (iCloud) entitlements go on the app alone, which is what carries the profile.
codesign --force --sign "$IDENTITY" "$CONTENTS/MacOS/BreadboardStudioMCP"
codesign --force --sign "$IDENTITY" "$CONTENTS/Frameworks/SFGiant.framework"
if [[ -n "$PROFILE" ]]; then
    cp "$PROFILE" "$CONTENTS/embedded.provisionprofile"
    ENTITLEMENTS="$(mktemp)"
    cp "$ROOT/scripts/BreadboardStudio-macOS.entitlements" "$ENTITLEMENTS"
    # Share Anywhere needs CloudKit, which macOS only allows if the profile grants it.
    DECODED="$(mktemp)"
    security cms -D -i "$PROFILE" -o "$DECODED"
    CONTAINER="iCloud.com.breadboardstudio.app"
    if /usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.developer.icloud-container-identifiers" "$DECODED" 2>/dev/null |
        grep -qF "$CONTAINER"; then
        /usr/libexec/PlistBuddy \
            -c "Add :com.apple.developer.icloud-services array" \
            -c "Add :com.apple.developer.icloud-services:0 string CloudKit" \
            -c "Add :com.apple.developer.icloud-container-identifiers array" \
            -c "Add :com.apple.developer.icloud-container-identifiers:0 string $CONTAINER" \
            "$ENTITLEMENTS"
        echo "Share Anywhere is on"
    else
        echo "The profile has no CloudKit container $CONTAINER: Share Anywhere is off"
    fi
    rm -f "$DECODED"
    codesign --force --sign "$IDENTITY" --entitlements "$ENTITLEMENTS" "$APP"
    rm -f "$ENTITLEMENTS"
    echo "Signed with Apple Development and iCloud sync"
else
    codesign --force --sign - "$APP"
    echo "Signed ad hoc: no iCloud sync"
fi
codesign --verify --deep --strict "$APP"

# Register the document type, icon and extensions with Launch Services and PlugInKit (no launch).
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f -R "$APP"
for appex in "$CONTENTS/PlugIns/"*.appex; do
    pluginkit -a "$appex"
done
# The thumbnail agent caches its extension list; without a restart it keeps using the plain-text fallback.
launchctl kickstart -k "gui/$(id -u)/com.apple.quicklook.ThumbnailsAgent" >/dev/null 2>&1 || true

echo "Built $APP ($VERSION, build $BUILD_NUMBER)"
