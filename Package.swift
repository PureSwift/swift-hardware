// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "swift-hardware",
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
        .package(url: "https://github.com/apple/swift-system.git", from: "1.9.0"),
        .package(url: "https://github.com/PureSwift/Netlink.git", exact: "1.3.2"),
        .package(url: "https://github.com/PureSwift/DBus.git", exact: "0.3.1"),
    ],
    targets: [
        .target(
            name: "HardwareKit",
            dependencies: [
                .product(name: "Netlink", package: "Netlink"),
                .product(name: "SystemPackage", package: "swift-system"),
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
                .product(name: "UPower", package: "DBus"),
                .product(name: "Login1", package: "DBus"),
                .product(name: "ScreenSaver", package: "DBus"),
            ],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "HardwareKitTests",
            dependencies: ["HardwareKit"]
        ),
        .testTarget(
            name: "HardwareKitDBusTests",
            dependencies: ["HardwareKitDBus", .product(name: "DBus", package: "DBus")]
        ),
    ]
)
