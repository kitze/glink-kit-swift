// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "GlinkKit",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "GlinkCore",
            targets: ["GlinkCore"]
        ),
        .library(
            name: "GlinkKit",
            targets: ["GlinkKit"]
        ),
    ],
    targets: [
        .target(
            name: "GlinkCore",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .target(
            name: "GlinkKit",
            dependencies: ["GlinkCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "GlinkKitTests",
            dependencies: ["GlinkCore", "GlinkKit"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
