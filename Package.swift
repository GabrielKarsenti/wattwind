// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "wattwind",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "wattwind", targets: ["Wattwind"]),
        .executable(name: "wattwind-gui", targets: ["WattwindApp"]),
        .executable(name: "wattwind-fan-helper", targets: ["WattwindFanHelper"]),
        .library(name: "WattwindCore", targets: ["WattwindCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.3.0")
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(
            name: "CProcInfo",
            publicHeadersPath: "."
        ),
        .target(
            name: "CActivity",
            linkerSettings: [
                .linkedFramework("CoreFoundation"),
                .linkedFramework("IOKit"),
                .linkedLibrary("IOReport"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "WattwindCore",
            dependencies: ["CActivity", "CProcInfo", "CSQLite"]
        ),
        .executableTarget(
            name: "Wattwind",
            dependencies: [
                "WattwindCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ]
        ),
        .target(
            name: "CFanHardware",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .target(
            name: "FanKit",
            dependencies: ["CFanHardware"]
        ),
        .executableTarget(
            name: "WattwindFanHelper",
            dependencies: ["FanKit", "CFanHardware"]
        ),
        .target(
            name: "CChargeLimit",
            linkerSettings: [.linkedFramework("Foundation")]
        ),
        .executableTarget(
            name: "WattwindApp",
            dependencies: ["WattwindCore", "FanKit", "CChargeLimit"],
            resources: [.process("Resources")],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts")
            ]
        ),
        .testTarget(
            name: "WattwindCoreTests",
            dependencies: ["WattwindCore"]
        )
    ]
)
