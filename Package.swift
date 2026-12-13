// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "PopJSON",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .tvOS(.v18),
        .watchOS(.v11),
        .visionOS(.v2),
    ],
    products: [
        .library(
            name: "PopJSON",
            targets: ["PopJSON"]
        ),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "PopJSON",
            dependencies: []
        ),
        .testTarget(
            name: "PopJSONTests",
            dependencies: ["PopJSON"]
        ),
    ]
)
