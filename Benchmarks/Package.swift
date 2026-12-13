// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "PopJSONBenchmarks",
    platforms: [
        .macOS(.v14),
    ],
    dependencies: [
        .package(name: "PopJSON", path: ".."),
        .package(url: "https://github.com/mattt/swift-yyjson.git", from: "0.6.1"),
    ],
    targets: [
        .executableTarget(
            name: "PopJSONBenchmark",
            dependencies: [
                .product(name: "PopJSON", package: "PopJSON"),
                .product(name: "YYJSON", package: "swift-yyjson"),
            ]
        ),
    ]
)
