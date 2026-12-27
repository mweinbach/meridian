// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Meridian",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "Meridian", targets: ["Meridian"]),
        .library(name: "MeridianAgent", targets: ["MeridianAgent"]),
        .library(name: "MeridianAndroid", type: .dynamic, targets: ["MeridianAndroid"]),
        .executable(name: "meridian", targets: ["MeridianCLI"]),
        .executable(name: "meridian-metal", targets: ["MeridianMetal"]),
        .executable(name: "meridian-studio", targets: ["MeridianStudio"]),
    ],
    targets: [
        .target(name: "COcean"),
        .target(name: "CUFBX", exclude: ["LICENSE"]),
        .target(name: "CWindowsFiles"),
        .target(name: "Meridian", dependencies: [
            "COcean", "CUFBX", .target(name: "CWindowsFiles", condition: .when(platforms: [.windows])),
        ]),
        .target(name: "MeridianAgent", dependencies: ["Meridian"]),
        .executableTarget(name: "MeridianCLI", dependencies: ["Meridian", "MeridianAgent"]),
        .executableTarget(name: "MeridianMetal", dependencies: ["Meridian"]),
        .executableTarget(name: "MeridianStudio", dependencies: ["Meridian", "MeridianAgent"]),
        .target(name: "CAndroidApp", linkerSettings: [
            .linkedLibrary("android", .when(platforms: [.android])),
            .linkedLibrary("aaudio", .when(platforms: [.android])),
            .linkedLibrary("EGL", .when(platforms: [.android])),
            .linkedLibrary("GLESv3", .when(platforms: [.android])),
            .linkedLibrary("dl", .when(platforms: [.android])),
            .linkedLibrary("log", .when(platforms: [.android])),
        ]),
        .target(name: "MeridianAndroidGL", dependencies: [
            "Meridian", .target(name: "CAndroidApp", condition: .when(platforms: [.android])),
        ], path: "Desktop/Sources/MeridianGL"),
        .target(name: "MeridianAndroid", dependencies: [
            "Meridian", .target(name: "CAndroidApp", condition: .when(platforms: [.android])),
            .target(name: "MeridianAndroidGL", condition: .when(platforms: [.android])),
        ]),
        .testTarget(name: "MeridianTests", dependencies: ["Meridian"]),
        .testTarget(name: "MeridianAgentTests", dependencies: ["MeridianAgent", "Meridian"]),
        .testTarget(name: "MeridianStudioTests", dependencies: ["MeridianStudio", "MeridianAgent", "Meridian"]),
        .testTarget(name: "MeridianAndroidTests", dependencies: ["MeridianAndroid", "Meridian"], path: "Android/Tests"),
    ]
)

#if os(macOS)
// Opt-in delivery checks use the actual Metal CLI and an independent AVFoundation reader.
package.products.append(.executable(name: "meridian-verify-delivery", targets: ["MeridianDelivery"]))
package.targets.append(.executableTarget(name: "MeridianDelivery", dependencies: ["Meridian", "MeridianAgent"],
                                         path: "Examples/SecondCup/Delivery"))
package.targets.append(.testTarget(name: "MeridianDeliveryTests", dependencies: ["MeridianDelivery", "Meridian"]))
#endif
