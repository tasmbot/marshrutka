// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Marshrutka",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "MarshrutkaCore", path: "Marshrutka/Core", swiftSettings: [.define("PUBLIC_ZIP"), .define("STANDALONE")]),
        .testTarget(name: "MarshrutkaTests", dependencies: ["MarshrutkaCore"], path: "MarshrutkaTests")
    ]
)
