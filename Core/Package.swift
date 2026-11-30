// swift-tools-version: 6.2

import PackageDescription

let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "Core",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
    ],
    products: [
        .library(name: "ShiplineCore", targets: ["ShiplineCore"]),
    ],
    targets: [
        .target(name: "ShiplineCore", swiftSettings: approachableConcurrency),
        .testTarget(
            name: "ShiplineCoreTests",
            dependencies: ["ShiplineCore"],
            swiftSettings: approachableConcurrency
        ),
    ]
)
