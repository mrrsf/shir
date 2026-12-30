// swift-tools-version:5.9
// ShirKosher: the kosher filter from Shir's Kotlin app (original Kotlin sources kept in Tools/kotlin), ported 1:1 to pure Swift + Foundation.
// Builds and tests on Linux (e.g. a Raspberry Pi) as well as Apple platforms.
import PackageDescription

let package = Package(
    name: "ShirKosher",
    products: [
        .library(name: "ShirKosher", targets: ["ShirKosher"]),
    ],
    targets: [
        .target(
            name: "ShirKosher",
            resources: [.copy("Resources/kosher_seed.json"), .copy("Resources/kosher_ids.json")]
        ),
        .testTarget(
            name: "ShirKosherTests",
            dependencies: ["ShirKosher"],
            resources: [.copy("Resources/cases.json"), .copy("Resources/expected.json")]
        ),
    ]
)
