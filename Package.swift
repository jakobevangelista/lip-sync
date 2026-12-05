// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LipSync",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "LipSyncCore",
            targets: ["LipSyncCore"]
        ),
        .executable(
            name: "LipSync",
            targets: ["LipSync"]
        ),
    ],
    dependencies: [
        // Opt out of TTS, Diarizer, and the Rust NeMo text-processing staticlib
        // so LipSync stays lean and compiles only the Core ML ANE ASR stack.
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            from: "0.18.5",
            traits: []
        )
    ],
    targets: [
        .target(
            name: "LipSyncCore",
            path: "Sources/LipSyncCore"
        ),
        .executableTarget(
            name: "LipSync",
            dependencies: [
                "LipSyncCore",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/LipSync",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "LipSyncCoreTests",
            dependencies: ["LipSyncCore"],
            path: "Tests/LipSyncCoreTests"
        ),
    ]
)
