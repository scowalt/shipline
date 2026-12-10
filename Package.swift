// swift-tools-version: 6.2

import PackageDescription

let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let simulatorPushEntitlements: [LinkerSetting] = Context.environment["SHIPLINE_SIM_PUSH_ENTITLEMENTS"].map {
    [.unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__entitlements", "-Xlinker", $0])]
} ?? []

let package = Package(
    name: "Shipline",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
    ],
    products: [
        .library(name: "Shipline", targets: ["Shipline"]),
        .library(name: "ShiplineWidget", targets: ["ShiplineWidget"]),
        .library(name: "ShiplineKit", targets: ["ShiplineKit"]),
    ],
    dependencies: [
        .package(path: "Core"),
    ],
    targets: [
        .target(
            name: "Shipline",
            dependencies: ["ShiplineKit", .product(name: "ShiplineCore", package: "Core")],
            swiftSettings: approachableConcurrency + [.defaultIsolation(MainActor.self)],
            linkerSettings: simulatorPushEntitlements
        ),
        .target(
            name: "ShiplineWidget",
            dependencies: ["ShiplineKit", .product(name: "ShiplineCore", package: "Core")],
            swiftSettings: approachableConcurrency + [.defaultIsolation(MainActor.self)],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-u", "-Xlinker", "_main"])]
        ),
        .target(
            name: "ShiplineKit",
            dependencies: [.product(name: "ShiplineCore", package: "Core")],
            swiftSettings: approachableConcurrency
        ),
    ]
)
