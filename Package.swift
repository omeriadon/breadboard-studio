// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "BreadboardStudio",
    platforms: [
        .macOS(.v27)
    ],
    products: [
        .library(name: "CircuitCore", targets: ["CircuitCore"]),
        .library(name: "CircuitEngine", targets: ["CircuitEngine"]),
        .library(name: "CircuitCanvas", targets: ["CircuitCanvas"]),
        .executable(name: "BreadboardStudio", targets: ["BreadboardStudioApp"])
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
                .swiftLanguageMode(.v5),
                // Swift 6.4 (Xcode 27.3 RC) crashes optimizing several functions in this
                // module. Remove once a release build succeeds without it.
                .unsafeFlags(["-Onone"], .when(configuration: .release))
            ]
        ),
        .executableTarget(
            name: "BreadboardStudioApp",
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
