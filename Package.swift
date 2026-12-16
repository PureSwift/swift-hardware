// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "swift-hardware",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        .library(
            name: "HardwareKit",
            targets: ["HardwareKit"]
        ),
        .library(
            name: "CHardwareVolumes",
            targets: ["CHardwareVolumes"]
        ),
        .library(
            name: "HardwareKitDBus",
            targets: ["HardwareKitDBus"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-system.git", from: "1.9.0"),
        .package(url: "https://github.com/PureSwift/Netlink.git", from: "1.3.3"),
        .package(url: "https://github.com/PureSwift/DBus.git", from: "0.3.3"),
    ],
    targets: [
        .target(
            name: "CHardwareVolumes"
        ),
        .target(
            name: "HardwareKit",
            dependencies: [
                "CHardwareVolumes",
                .product(name: "Netlink", package: "Netlink", condition: .when(platforms: [.linux])),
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
                .product(name: "SystemPackage", package: "swift-system"),
                .product(name: "DBus", package: "DBus", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "UPower", package: "DBus", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "Login1", package: "DBus", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "ScreenSaver", package: "DBus", condition: .when(platforms: [.macOS, .linux])),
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
            dependencies: [
                "HardwareKitDBus",
                .product(name: "Login1", package: "DBus", condition: .when(platforms: [.linux])),
                .product(name: "DBus", package: "DBus", condition: .when(platforms: [.macOS, .linux])),
            ]
        ),
    ]
)
