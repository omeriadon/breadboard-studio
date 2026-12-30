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
    dependencies: [
        .package(url: "https://github.com/edwardsanchez/sf-giant.git", exact: "1.0.0"),
        .package(url: "https://github.com/mrkai77/Haze", revision: "103cc23fbe72fd7afba04b83d5b5cc791b54d7db")
    ],
    targets: [
        .target(
            name: "CircuitCore",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "CircuitEngine",
            dependencies: ["CircuitCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "CircuitCanvas",
            dependencies: ["CircuitCore", "CircuitEngine"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                // Swift 6.4 (Xcode 27.3 RC) crashes optimizing several functions in this
                // module. Remove once a release build succeeds without it.
                .unsafeFlags(["-Onone"], .when(configuration: .release))
            ]
        ),
        .executableTarget(
            name: "BreadboardStudioApp",
            dependencies: [
                "CircuitCore", "CircuitEngine", "CircuitCanvas",
                .product(name: "SFGiant", package: "sf-giant"),
                .product(name: "Haze", package: "Haze")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            plugins: [
                .plugin(name: "SFGiantBaker", package: "sf-giant")
            ]
        ),
        .testTarget(
            name: "CircuitCoreTests",
            dependencies: ["CircuitCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "CircuitEngineTests",
            dependencies: ["CircuitCore", "CircuitEngine", "BreadboardStudioApp"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
