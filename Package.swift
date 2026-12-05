// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ThunderDisplay",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ThunderDisplayCore",
            targets: ["ThunderDisplayCore"]
        ),
        .executable(
            name: "ThunderDisplay",
            targets: ["ThunderDisplayApp"]
        )
    ],
    targets: [
        .target(
            name: "CGVirtualDisplayBridge",
            path: "Sources/CGVirtualDisplayBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Foundation")
            ]
        ),
        .target(
            name: "ThunderDisplayCore",
            dependencies: ["CGVirtualDisplayBridge"],
            path: "Sources/ThunderDisplayCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("IOKit"),
                .linkedFramework("Metal"),
                .linkedFramework("Network"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("VideoToolbox")
            ]
        ),
        .executableTarget(
            name: "ThunderDisplayApp",
            dependencies: ["ThunderDisplayCore"],
            path: "Sources/ThunderDisplayApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "ThunderDisplayCoreTests",
            dependencies: ["ThunderDisplayCore"],
            path: "Tests/ThunderDisplayCoreTests"
        )
    ]
)
