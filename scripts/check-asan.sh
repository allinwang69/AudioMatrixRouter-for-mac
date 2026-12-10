#!/bin/zsh
set -euo pipefail
source "${0:A:h}/common.sh"
ASAN_DIR="$BUILD_DIR/asan"
mkdir -p "$ASAN_DIR"
typeset -a asan_objects=()
for asan_source in "$PROJECT_DIR"/Sources/AudioMatrixDSP/*.c; do
    asan_object="$ASAN_DIR/${asan_source:t:r}.o"
    clang -std=c11 -O1 -g -fsanitize=address -fno-omit-frame-pointer -fblocks \
        -target "$TARGET_TRIPLE" -isysroot "$SDK_PATH" \
        -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -c "$asan_source" -o "$asan_object"
    asan_objects+=("$asan_object")
done
libtool -static -o "$ASAN_DIR/libAudioMatrixDSP.a" "${asan_objects[@]}"
clang -std=c11 -O1 -g -fsanitize=address -fblocks \
    -target "$TARGET_TRIPLE" -isysroot "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    "$PROJECT_DIR/Tests/AudioMatrixDSPCTests/AudioMatrixDSPCTests.c" \
    "$ASAN_DIR/libAudioMatrixDSP.a" -framework CoreAudio -framework AudioToolbox \
    -framework Accelerate -o "$ASAN_DIR/AudioMatrixDSPTests"
"$ASAN_DIR/AudioMatrixDSPTests"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc -O -g -sanitize=address -whole-module-optimization -emit-object -emit-module \
    -parse-as-library -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -module-name AudioMatrixCore \
    "$PROJECT_DIR"/Sources/AudioMatrixCore/*.swift \
    -emit-module-path "$ASAN_DIR/AudioMatrixCore.swiftmodule" -o "$ASAN_DIR/AudioMatrixCore.o"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc -g -sanitize=address -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -I "$ASAN_DIR" \
    "$PROJECT_DIR/Tests/CoreModelOfflineTests/main.swift" \
    "$ASAN_DIR/AudioMatrixCore.o" "$ASAN_DIR/libAudioMatrixDSP.a" -o "$ASAN_DIR/CoreModelOfflineTests"
"$ASAN_DIR/CoreModelOfflineTests"
print "AddressSanitizer C and Swift core checks passed."
