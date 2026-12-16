// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ShirLab",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "ShirLab", targets: ["ShirLab"])],
    targets: [
        .target(name: "ShirLab", resources: [.copy("Resources/shir.js")],
                swiftSettings: [.swiftLanguageMode(.v5)],
                // Link against the iOS 27 SDK so the app fills large screens (iPhone Duo) instead of being letterboxed.
                linkerSettings: [.unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "ios", "-Xlinker", "17.0", "-Xlinker", "27.2"])]),
    ]
)
