#!/bin/zsh

set -euo pipefail

source "${0:A:h}/common.sh"

DIST_DIR="$PROJECT_DIR/dist"
APP_PATH="$DIST_DIR/AudioMatrixRouter.app"
RELEASES_DIR="$PROJECT_DIR/Releases"
CONTENTS_PATH="$APP_PATH/Contents"
MACOS_PATH="$CONTENTS_PATH/MacOS"
RESOURCES_PATH="$CONTENTS_PATH/Resources"
ICON_SOURCE="$PROJECT_DIR/AppBundle/AppIconBase.png"
SPECTRUM_HTML_SOURCE="$PROJECT_DIR/AppBundle/CalibrationSpectrumExplorer.html"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
ICON_PATH="$BUILD_DIR/AppIcon.icns"

build_dsp_object
build_core_object

CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -O \
    -whole-module-optimization \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    -I "$BUILD_DIR" \
    "$PROJECT_DIR"/Sources/AudioMatrixRouter/*.swift \
    "$BUILD_DIR/AudioMatrixCore.o" \
    "$BUILD_DIR/libAudioMatrixDSP.a" \
    -framework Network \
    -o "$BUILD_DIR/AudioMatrixRouter"

CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -O \
    -whole-module-optimization \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    -I "$BUILD_DIR" \
    "$PROJECT_DIR/Sources/AudioMatrixProbe/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" \
    "$BUILD_DIR/libAudioMatrixDSP.a" \
    -o "$BUILD_DIR/AudioMatrixProbe"

rm -rf "$APP_PATH"
mkdir -p "$MACOS_PATH" "$RESOURCES_PATH" "$DIST_DIR"
cp "$BUILD_DIR/AudioMatrixRouter" "$MACOS_PATH/AudioMatrixRouter"
cp "$PROJECT_DIR/AppBundle/Info.plist" "$CONTENTS_PATH/Info.plist"
cp "$BUILD_DIR/AudioMatrixProbe" "$DIST_DIR/AudioMatrixProbe"
mkdir -p "$CONTENTS_PATH/Helpers"
swiftc -O -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" -module-cache-path "$MODULE_CACHE_DIR" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -I "$BUILD_DIR" "$PROJECT_DIR/Sources/AMRControl/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" "$BUILD_DIR/libAudioMatrixDSP.a" -o "$CONTENTS_PATH/Helpers/amrctl"

if [[ ! -f "$ICON_SOURCE" ]]; then
    print -u2 "Missing app icon source: $ICON_SOURCE"
    exit 1
fi
if [[ ! -f "$SPECTRUM_HTML_SOURCE" ]]; then
    print -u2 "Missing calibration spectrum explorer HTML: $SPECTRUM_HTML_SOURCE"
    exit 1
fi
cp "$SPECTRUM_HTML_SOURCE" "$RESOURCES_PATH/CalibrationSpectrumExplorer.html"

# macOS iconsets need both 1x and 2x members and alpha-capable PNGs. The
# checked-in square SDR base PNG is resized into all required iconset sizes.
rm -rf "$ICONSET_DIR" "$ICON_PATH"
mkdir -p "$ICONSET_DIR"
ICON_TOOL="$BUILD_DIR/make-app-icon"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -O \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    "$PROJECT_DIR/scripts/make-app-icon.swift" \
    -o "$ICON_TOOL"
"$ICON_TOOL" "$ICON_SOURCE" "$ICONSET_DIR"
ICNS_TOOL="$BUILD_DIR/pack-icns"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -O \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    "$PROJECT_DIR/scripts/pack-icns.swift" \
    -o "$ICNS_TOOL"
"$ICNS_TOOL" "$ICONSET_DIR" "$ICON_PATH"
cp "$ICON_PATH" "$RESOURCES_PATH/AppIcon.icns"

plutil -lint "$CONTENTS_PATH/Info.plist" >/dev/null

SIGN_IDENTITY="${SIGN_IDENTITY:--}"
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_PATH"

APP_VERSION="$(plutil -extract CFBundleShortVersionString raw "$CONTENTS_PATH/Info.plist")"
APP_BUILD="$(plutil -extract CFBundleVersion raw "$CONTENTS_PATH/Info.plist")"
ARCHIVED_APP_PATH="$RELEASES_DIR/AudioMatrixRouter-${APP_VERSION}-build${APP_BUILD}.app"
mkdir -p "$RELEASES_DIR"
if [[ -e "$ARCHIVED_APP_PATH" ]]; then
    print "Archive preserved (not overwritten): $ARCHIVED_APP_PATH"
else
    ditto "$APP_PATH" "$ARCHIVED_APP_PATH"
    codesign --verify --deep --strict "$ARCHIVED_APP_PATH"
    print "Archived: $ARCHIVED_APP_PATH"
fi

print "Built: $APP_PATH"
print "Probe: $DIST_DIR/AudioMatrixProbe"
print "SDK:   $SDK_PATH"
