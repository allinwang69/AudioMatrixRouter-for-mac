// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "AudioMatrixRouter",
    platforms: [
        .macOS("15.0")
    ],
    products: [
        .library(name: "AudioMatrixCore", targets: ["AudioMatrixCore"]),
        .executable(name: "AudioMatrixRouter", targets: ["AudioMatrixRouter"]),
        .executable(name: "AudioMatrixProbe", targets: ["AudioMatrixProbe"]),
        .executable(name: "amrctl", targets: ["AMRControl"])
    ],
    targets: [
        .target(
            name: "AudioMatrixDSP",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox")
            ]
        ),
        .target(
            name: "AudioMatrixCore",
            dependencies: ["AudioMatrixDSP"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox")
            ]
        ),
        .executableTarget(
            name: "AudioMatrixRouter",
            dependencies: ["AudioMatrixCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Network")
            ]
        ),
        .executableTarget(
            name: "AudioMatrixProbe",
            dependencies: ["AudioMatrixCore"]
        ),
        .executableTarget(name: "AMRControl", dependencies: ["AudioMatrixCore"]),
        .testTarget(
            name: "AudioMatrixCoreTests",
            dependencies: ["AudioMatrixCore", "AudioMatrixDSP"]
        )
    ]
)
