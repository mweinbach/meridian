// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "sweep",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "/Users/mweinbach/.t3/worktrees/game-engine/t3-f27f3141-d4ed9bb37fa7e333")],
    targets: [.executableTarget(name: "trace", dependencies: [.product(name: "Meridian", package: "t3-f27f3141-d4ed9bb37fa7e333")]), .executableTarget(name: "sweep", dependencies: [.product(name: "Meridian", package: "t3-f27f3141-d4ed9bb37fa7e333")],
        swiftSettings: [.unsafeFlags(["-Onone"], .when(configuration: .debug))])]
)
