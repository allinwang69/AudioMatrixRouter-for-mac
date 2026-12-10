#!/bin/zsh

set -euo pipefail

source "${0:A:h}/common.sh"

CHECK_DIR="$BUILD_DIR/check"
mkdir -p "$CHECK_DIR"

has_pattern() {
    if command -v rg >/dev/null 2>&1; then
        rg --quiet "$1" "$2"
    else
        grep -Eq "$1" "$2"
    fi
}

print "[1/8] C11 realtime DSP syntax"
clang \
    -std=c11 \
    -fblocks \
    -Wall \
    -Wextra \
    -Werror \
    -target "$TARGET_TRIPLE" \
    -isysroot "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    -fsyntax-only "$PROJECT_DIR"/Sources/AudioMatrixDSP/*.c

print "[2/8] Offline matrix behavior"
clang \
    -std=c11 \
    -O2 \
    -fblocks \
    -target "$TARGET_TRIPLE" \
    -isysroot "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    "$PROJECT_DIR"/Sources/AudioMatrixDSP/*.c \
    "$PROJECT_DIR/Tests/AudioMatrixDSPCTests/AudioMatrixDSPCTests.c" \
    -framework CoreAudio \
    -framework AudioToolbox \
    -framework Accelerate \
    -o "$CHECK_DIR/AudioMatrixDSPTests"
"$CHECK_DIR/AudioMatrixDSPTests"
clang -std=c11 -O1 -g -fblocks -fsanitize=address -target "$TARGET_TRIPLE" -isysroot "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" "$PROJECT_DIR"/Sources/AudioMatrixDSP/*.c \
    "$PROJECT_DIR/Tests/AudioMatrixDSPCTests/ProgramRecordingTests.c" \
    -framework CoreAudio -framework AudioToolbox -framework Accelerate -o "$CHECK_DIR/ProgramRecordingCTests"
"$CHECK_DIR/ProgramRecordingCTests"

print "[3/8] Core Audio control plane typecheck"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -typecheck \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    -module-name AudioMatrixCore \
    "$PROJECT_DIR"/Sources/AudioMatrixCore/*.swift

print "[4/8] Executable core migration and parser tests"
build_dsp_object
build_core_object
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    -I "$BUILD_DIR" \
    "$PROJECT_DIR/Tests/CoreModelOfflineTests/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" \
    "$BUILD_DIR/libAudioMatrixDSP.a" \
    -o "$CHECK_DIR/CoreModelOfflineTests"
"$CHECK_DIR/CoreModelOfflineTests"
swiftc -O -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" -module-cache-path "$MODULE_CACHE_DIR" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -I "$BUILD_DIR" \
    "$PROJECT_DIR/Tests/ProgramRecordingOfflineTests/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" "$BUILD_DIR/libAudioMatrixDSP.a" -o "$CHECK_DIR/ProgramRecordingOfflineTests"
"$CHECK_DIR/ProgramRecordingOfflineTests"

print "[5/8] Offline sweep deconvolution"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -O \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    -I "$BUILD_DIR" \
    "$PROJECT_DIR/Tests/SweepAnalyzerOfflineTests/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" \
    "$BUILD_DIR/libAudioMatrixDSP.a" \
    -o "$CHECK_DIR/SweepAnalyzerOfflineTests"
"$CHECK_DIR/SweepAnalyzerOfflineTests"

print "[6/8] Active-page residency policy"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -parse-as-library \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    "$PROJECT_DIR/Sources/AudioMatrixRouter/CalibrationRunCoordinator.swift" \
    "$PROJECT_DIR/Tests/CalibrationRunCoordinatorTests/main.swift" \
    -o "$CHECK_DIR/CalibrationRunCoordinatorTests"
"$CHECK_DIR/CalibrationRunCoordinatorTests"
if has_pattern '(^|[^[:alnum:]_])TabView[[:space:]]*\(' \
    "$PROJECT_DIR/Sources/AudioMatrixRouter/ContentView.swift"; then
    print -u2 "ContentView must mount only the selected page; native TabView reintroduces hidden-page Observation/layout retention."
    exit 1
fi
if ! has_pattern 'switch selectedPage' \
    "$PROJECT_DIR/Sources/AudioMatrixRouter/ContentView.swift"; then
    print -u2 "ContentView is missing the selected-page-only switch boundary."
    exit 1
fi

print "[7/8] SwiftUI app & helper CLI typecheck"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -typecheck \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    -I "$BUILD_DIR" \
    "$PROJECT_DIR"/Sources/AudioMatrixRouter/*.swift
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -typecheck \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    -I "$BUILD_DIR" \
    "$PROJECT_DIR/Sources/AMRControl/main.swift"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -typecheck \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    -I "$BUILD_DIR" \
    "$PROJECT_DIR/Sources/AudioMatrixProbe/main.swift"

print "[8/8] Gain ledger and long-FIR numerical verification"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -swift-version 5 \
    -target "$TARGET_TRIPLE" \
    -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" \
    -I "$BUILD_DIR" \
    "$PROJECT_DIR/Tests/CorrectionFoundationTests/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" \
    "$BUILD_DIR/libAudioMatrixDSP.a" \
    -o "$CHECK_DIR/CorrectionFoundationTests"
"$CHECK_DIR/CorrectionFoundationTests"

print "[Bass] Acoustic sum, evidence persistence and retake isolation"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -O -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -I "$BUILD_DIR" \
    "$PROJECT_DIR/Tests/BassAcousticOfflineTests/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" "$BUILD_DIR/libAudioMatrixDSP.a" \
    -o "$CHECK_DIR/BassAcousticOfflineTests"
"$CHECK_DIR/BassAcousticOfflineTests"

print "[Profiles] In-app Matrix routing persistence, remapping and playback admission"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -O -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -I "$BUILD_DIR" \
    "$PROJECT_DIR/Tests/MatrixRoutingProfileTests/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" "$BUILD_DIR/libAudioMatrixDSP.a" \
    -o "$CHECK_DIR/MatrixRoutingProfileTests"
"$CHECK_DIR/MatrixRoutingProfileTests"

print "[Loudness] Quick-switch settings preservation and actual/intent status"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR" \
swiftc \
    -O -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -I "$BUILD_DIR" \
    "$PROJECT_DIR/Tests/LoudnessQuickControlTests/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" "$BUILD_DIR/libAudioMatrixDSP.a" \
    -o "$CHECK_DIR/LoudnessQuickControlTests"
"$CHECK_DIR/LoudnessQuickControlTests"
if has_pattern '@AppStorage\("loudnessRuntimeEnabled"\)' "$PROJECT_DIR/Sources/AudioMatrixRouter/LoudnessView.swift"; then
    print -u2 "Loudness page must use the shared Store enable command, not an independent AppStorage enable observer."
    exit 1
fi

print "[LAN] Strict quick-command decoding"
swiftc \
    -O -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" \
    -module-cache-path "$MODULE_CACHE_DIR" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -I "$BUILD_DIR" \
    "$PROJECT_DIR/Tests/LANQuickCommandTests/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" "$BUILD_DIR/libAudioMatrixDSP.a" \
    -o "$CHECK_DIR/LANQuickCommandTests"
"$CHECK_DIR/LANQuickCommandTests"

print "[Automation] Bounded adaptive FIR and interrupted profile recovery"
swiftc -O -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" -module-cache-path "$MODULE_CACHE_DIR" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -I "$BUILD_DIR" \
    "$PROJECT_DIR/Tests/AutomaticCalibrationTests/main.swift" "$BUILD_DIR/AudioMatrixCore.o" "$BUILD_DIR/libAudioMatrixDSP.a" \
    -o "$CHECK_DIR/AutomaticCalibrationTests"
"$CHECK_DIR/AutomaticCalibrationTests"

print "[MCP] Calibration catalogue, nested schemas and measurement coverage"
swiftc -O -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" -module-cache-path "$MODULE_CACHE_DIR" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -I "$BUILD_DIR" \
    "$PROJECT_DIR/Tests/CalibrationMCPTests/main.swift" "$BUILD_DIR/AudioMatrixCore.o" "$BUILD_DIR/libAudioMatrixDSP.a" \
    -o "$CHECK_DIR/CalibrationMCPTests"
"$CHECK_DIR/CalibrationMCPTests"

print "[MCP IPC] Local CFMessagePort control bridge"
swiftc -Onone -parse-as-library -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" -module-cache-path "$MODULE_CACHE_DIR" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -I "$BUILD_DIR" \
    "$PROJECT_DIR/Sources/AudioMatrixRouter/CalibrationMessagePort.swift" \
    "$PROJECT_DIR/Tests/AutomaticControlPortTests/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" "$BUILD_DIR/libAudioMatrixDSP.a" \
    -o "$CHECK_DIR/AutomaticControlPortTests"
"$CHECK_DIR/AutomaticControlPortTests"

print "[MCP Integration] Controller dispatch, bounds, isolation and recovery"
APP_SOURCES_NO_MAIN=("$PROJECT_DIR"/Sources/AudioMatrixRouter/*.swift)
APP_SOURCES_NO_MAIN=(${APP_SOURCES_NO_MAIN:#*/AudioMatrixRouterApp.swift})
swiftc -Onone -parse-as-library -swift-version 5 -target "$TARGET_TRIPLE" -sdk "$SDK_PATH" -module-cache-path "$MODULE_CACHE_DIR" \
    -I "$PROJECT_DIR/Sources/AudioMatrixDSP/include" -I "$BUILD_DIR" \
    "${APP_SOURCES_NO_MAIN[@]}" \
    "$PROJECT_DIR/Tests/CalibrationMCPIntegrationTests/main.swift" \
    "$BUILD_DIR/AudioMatrixCore.o" "$BUILD_DIR/libAudioMatrixDSP.a" \
    -framework Network \
    -o "$CHECK_DIR/CalibrationMCPIntegrationTests"
"$CHECK_DIR/CalibrationMCPIntegrationTests"

print "All checks passed."
