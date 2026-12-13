// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "PopJSON",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "PopJSON",
            targets: ["PopJSON"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/mattt/swift-yyjson.git", from: "0.6.1"),
    ],
    targets: [
        .target(
            name: "PopJSON",
            dependencies: []
        ),
        .executableTarget(
            name: "PopJSONBenchmark",
            dependencies: [
                "PopJSON",
                .product(name: "YYJSON", package: "swift-yyjson"),
            ]
        ),
        .testTarget(
            name: "PopJSONTests",
            dependencies: ["PopJSON"]
        ),
    ]
)
