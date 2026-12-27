// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "NetworkCheckKit",
    defaultLocalization: "fr",
    platforms: [
        .iOS(.v17),
        .tvOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "NetworkCheckKit", targets: ["NetworkCheckKit"]),
    ],
    targets: [
        .target(name: "NetworkCheckKit"),
        .testTarget(name: "NetworkCheckKitTests", dependencies: ["NetworkCheckKit"]),
    ]
)
