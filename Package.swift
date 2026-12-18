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
        .library(
            name: "HardwareKitAndroid",
            targets: ["HardwareKitAndroid"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-system.git", from: "1.9.0"),
        .package(url: "https://github.com/PureSwift/Netlink.git", from: "1.3.3"),
        .package(url: "https://github.com/PureSwift/DBus.git", from: "0.3.3"),
        // Java access on Android. These resolve on every platform but only build on Android.
        .package(url: "https://github.com/swiftlang/swift-java.git", branch: "main"),
        .package(url: "https://github.com/PureSwift/Android.git", branch: "master"),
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
        .target(
            name: "HardwareKitAndroid",
            dependencies: [
                "HardwareKit",
                .product(name: "SwiftJava", package: "swift-java", condition: .when(platforms: [.android])),
                .product(name: "JavaUtil", package: "swift-java", condition: .when(platforms: [.android])),
                .product(name: "AndroidOS", package: "Android", condition: .when(platforms: [.android])),
                .product(name: "AndroidContent", package: "Android", condition: .when(platforms: [.android])),
                .product(name: "AndroidApp", package: "Android", condition: .when(platforms: [.android])),
            ],
            exclude: ["swift-java.config"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "HardwareKitTests",
            dependencies: ["HardwareKit"]
        ),
        .testTarget(
            name: "HardwareKitAndroidTests",
            dependencies: ["HardwareKitAndroid", "HardwareKit"]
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
