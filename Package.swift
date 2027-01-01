// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "BreadboardStudio",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(name: "CircuitCore", targets: ["CircuitCore"]),
        .library(name: "CircuitEngine", targets: ["CircuitEngine"]),
        .library(name: "CircuitCanvas", targets: ["CircuitCanvas"]),
        .library(name: "CircuitSync", targets: ["CircuitSync"]),
        .executable(name: "BreadboardStudio", targets: ["BreadboardStudioApp"]),
        .executable(name: "BreadboardStudioMCP", targets: ["BreadboardStudioMCP"])
    ],
    dependencies: [
        .package(url: "https://github.com/edwardsanchez/sf-giant.git", exact: "1.0.0"),
        .package(url: "https://github.com/mrkai77/Haze", branch: "main"),
        .package(url: "https://github.com/MrKai77/Luminare", revision: "c0c6319c97600e0f621262edfa29beee27baeb19")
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
            name: "CircuitSync",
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
                // Richer trackpad haptics through a private framework. Remove this line
                // before an App Store or TestFlight build.
                .define("PRIVATE_HAPTICS"),
                // Swift 6.4 (Xcode 27.3 RC) crashes optimizing several functions in this
                // module. Remove once a release build succeeds without it.
                .unsafeFlags(["-Onone"], .when(configuration: .release))
            ]
        ),
        .executableTarget(
            name: "BreadboardStudioApp",
            dependencies: [
                "CircuitCore", "CircuitEngine", "CircuitCanvas", "CircuitSync",
                .product(name: "SFGiant", package: "sf-giant"),
                .product(name: "Haze", package: "Haze"),
                .product(name: "Luminare", package: "Luminare")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            plugins: [
                .plugin(name: "SFGiantBaker", package: "sf-giant")
            ]
        ),
        .executableTarget(
            name: "BreadboardStudioMCP",
            dependencies: ["CircuitCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "BreadboardQuickLook",
            dependencies: ["CircuitCore", "CircuitCanvas"],
            path: "QuickLookExtension/Shared",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "BreadboardQuickLookThumbnail",
            dependencies: ["BreadboardQuickLook"],
            path: "QuickLookExtension/Thumbnail",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .unsafeFlags(["-application-extension"])
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])
            ]
        ),
        .executableTarget(
            name: "BreadboardQuickLookPreview",
            dependencies: ["BreadboardQuickLook"],
            path: "QuickLookExtension/Preview",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .unsafeFlags(["-application-extension"])
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])
            ]
        ),
        .testTarget(
            name: "CircuitCoreTests",
            dependencies: ["CircuitCore", "CircuitEngine", "CircuitCanvas", "CircuitSync"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "CircuitSyncTests",
            dependencies: ["CircuitSync", "CircuitCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "CircuitEngineTests",
            dependencies: ["CircuitCore", "CircuitEngine", "CircuitSync", "BreadboardStudioApp", "BreadboardStudioMCP"],
            exclude: ["Fixtures"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
