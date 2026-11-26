// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HardwareKit",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "HardwareKit",
            targets: ["HardwareKit"]
        ),
        .library(
            name: "HardwareKitDBus",
            targets: ["HardwareKitDBus"]
        ),
    ],
    dependencies: [
        // Local clone with Socket-main (typed throws) conformance fixes;
        // switch back to PureSwift/Netlink once the fix lands upstream.
        .package(path: "../Netlink"),
        .package(url: "https://github.com/PureSwift/DBus.git", branch: "master"),
    ],
    targets: [
        .target(
            name: "HardwareKit",
            dependencies: [
                .product(name: "Netlink", package: "Netlink"),
            ],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency")
            ]
        ),
        .target(
            name: "HardwareKitDBus",
            dependencies: [
                "HardwareKit",
                .product(name: "DBus", package: "DBus"),
            ],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "HardwareKitTests",
            dependencies: ["HardwareKit"]
        ),
    ]
)
