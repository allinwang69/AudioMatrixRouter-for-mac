#!/bin/zsh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
BUILD_DIR="$PROJECT_DIR/.manual-build"
MODULE_CACHE_DIR="$BUILD_DIR/ModuleCache"
ARCHITECTURE="$(uname -m)"
TARGET_TRIPLE="$ARCHITECTURE-apple-macosx15.0"

function sdk_is_compatible() {
    local candidate="$1"
    local probe_cache
    probe_cache="$(mktemp -d /tmp/audiomatrix-sdk-probe.XXXXXX)"
    local rc=1
    if print 'import CoreAudio' | \
        CLANG_MODULE_CACHE_PATH="$probe_cache" \
        SWIFT_MODULECACHE_PATH="$probe_cache" \
        swiftc -typecheck -target "$TARGET_TRIPLE" -sdk "$candidate" - >/dev/null 2>&1; then
        rc=0
    fi
    rm -rf "$probe_cache"
    return $rc
}

function choose_sdk() {
    if [[ -n "${AUDIO_MATRIX_SDK:-}" ]]; then
        if [[ ! -d "$AUDIO_MATRIX_SDK" ]]; then
            print -u2 "AUDIO_MATRIX_SDK does not exist: $AUDIO_MATRIX_SDK"
            return 1
        fi
        print "$AUDIO_MATRIX_SDK"
        return 0
    fi

    local current_sdk
    current_sdk="$(xcrun --sdk macosx --show-sdk-path)"
    if sdk_is_compatible "$current_sdk"; then
        print "$current_sdk"
        return 0
    fi

    local fallback
    for fallback in \
        /Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk \
        /Library/Developer/CommandLineTools/SDKs/MacOSX15.sdk; do
        if [[ -d "$fallback" ]] && sdk_is_compatible "$fallback"; then
            print -u2 "Current SDK/toolchain mismatch; using compatible SDK: $fallback"
            print "$fallback"
            return 0
        fi
    done

    print -u2 "No compatible macOS SDK found. Install the matching full Xcode/Command Line Tools."
    return 1
}

SDK_PATH="$(choose_sdk)"


mkdir -p "$BUILD_DIR" "$MODULE_CACHE_DIR"

function build_dsp_object() {
    local objects=()
    local source
    for source in "$PROJECT_DIR"/Sources/AudioMatrixDSP/*.c; do
        local object="$BUILD_DIR/${source:t:r}.o"
        clang \
            -std=c11 \
            -O3 \
            -fblocks \
            -target "$TARGET_TRIPLE" \
            -isysroot "$SDK_PATH" \
            -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
            -c "$source" \
            -o "$object"
        objects+=("$object")
    done
    libtool -static -o "$BUILD_DIR/libAudioMatrixDSP.a" "${objects[@]}"
}

function build_core_object() {
    CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
    SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
    swiftc \
        -O \
        -whole-module-optimization \
        -emit-object \
        -emit-module \
        -parse-as-library \
        -swift-version 5 \
        -target "$TARGET_TRIPLE" \
        -sdk "$SDK_PATH" \
        -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
        -module-name AudioMatrixCore \
        "$PROJECT_DIR"/Sources/AudioMatrixCore/*.swift \
        -emit-module-path "$BUILD_DIR/AudioMatrixCore.swiftmodule" \
        -o "$BUILD_DIR/AudioMatrixCore.o"
}
