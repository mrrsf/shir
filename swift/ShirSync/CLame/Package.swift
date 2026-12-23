// swift-tools-version:5.9
import PackageDescription
let package = Package(name: "CLame", products: [.library(name: "CLame", targets: ["CLame"])],
    targets: [.target(name: "CLame", cSettings: [.define("HAVE_CONFIG_H"), .headerSearchPath("."), .headerSearchPath("mpglib"), .unsafeFlags(["-O2", "-w"])])])
