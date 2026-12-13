// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "PopJSON",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
        .tvOS(.v17),
        .watchOS(.v10),
        .visionOS(.v1),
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
