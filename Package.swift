// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoltCraft",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "CircuitCore", targets: ["CircuitCore"]),
        .library(name: "CircuitEngine", targets: ["CircuitEngine"]),
        .library(name: "CircuitCanvas", targets: ["CircuitCanvas"]),
        .executable(name: "VoltCraft", targets: ["VoltCraftApp"])
    ],
    targets: [
        .target(
            name: "CircuitCore",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .target(
            name: "CircuitEngine",
            dependencies: ["CircuitCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .target(
            name: "CircuitCanvas",
            dependencies: ["CircuitCore", "CircuitEngine"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "VoltCraftApp",
            dependencies: ["CircuitCore", "CircuitEngine", "CircuitCanvas"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "CircuitCoreTests",
            dependencies: ["CircuitCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "CircuitEngineTests",
            dependencies: ["CircuitCore", "CircuitEngine"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
