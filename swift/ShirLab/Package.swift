// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ShirLab",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "ShirLab", targets: ["ShirLab"])],
    dependencies: [.package(path: "../ShirKosher")],
    targets: [
        .target(name: "ShirLab", dependencies: ["ShirKosher"], resources: [.copy("Resources/shir.js"), .copy("Resources/logo.png"), .copy("Resources/icons"), .copy("Resources/Voice.mlmodelc")],
                swiftSettings: [.swiftLanguageMode(.v5)],
                // Link against the iOS 27 SDK so the app fills large screens (iPhone Duo) instead of being letterboxed.
                linkerSettings: [.unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "ios", "-Xlinker", "17.0", "-Xlinker", "27.2"])]),
    ]
)
