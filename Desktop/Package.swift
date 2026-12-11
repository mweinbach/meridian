// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MeridianDesktop",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MeridianGL", targets: ["MeridianGL"]),
        .executable(name: "meridian-play", targets: ["Player"]),
    ],
    dependencies: [.package(name: "Meridian", path: "..")],
    targets: [
        .systemLibrary(name: "CSDL3", pkgConfig: "sdl3", providers: [.brew(["sdl3"]), .apt(["libsdl3-dev"])]),
        .target(name: "MeridianGL", dependencies: ["CSDL3", .product(name: "Meridian", package: "Meridian")]),
        .executableTarget(name: "Player", dependencies: ["MeridianGL", "CSDL3", .product(name: "Meridian", package: "Meridian")]),
    ]
)
