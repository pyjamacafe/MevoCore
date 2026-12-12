// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MevoCore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MevoCoreKit",
            targets: ["MevoCoreKit"]
        ),
        .executable(
            name: "mevoctl",
            targets: ["mevoctl"]
        ),
        .executable(
            name: "MevoCoreControl",
            targets: ["MevoCoreControl"]
        ),
    ],
    targets: [
        .target(
            name: "MevoCoreKit",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreImage"),
            ]
        ),
        .executableTarget(
            name: "mevoctl",
            dependencies: ["MevoCoreKit"]
        ),
        .executableTarget(
            name: "MevoCoreControl",
            dependencies: ["MevoCoreKit"],
            swiftSettings: [
                .defaultIsolation(MainActor.self)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
            ]
        ),
        .testTarget(
            name: "MevoCoreKitTests",
            dependencies: ["MevoCoreKit"]
        ),
    ]
)
