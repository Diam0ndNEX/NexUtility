// swift-tools-version: 6.0
// NexDev: one feature group of NexUtility. Add tools under Sources/NexDev/ and list them in NexDevModule.swift.
// Third-party libraries for this group go in this file only (see docs/CONTRIBUTING.md).
import PackageDescription

let package = Package(
    name: "NexDev",
    platforms: [.iOS("27.0")],
    products: [.library(name: "NexDev", targets: ["NexDev"])],
    dependencies: [
        .package(path: "../NexCore"),
        .package(path: "../NexUI"),
        .package(url: "https://github.com/jpsim/Yams.git", "5.1.0"..<"7.0.0"),
    ],
    targets: [
        .target(name: "NexDev", dependencies: ["NexCore", "NexUI", .product(name: "Yams", package: "Yams")]),
        .testTarget(name: "NexDevTests", dependencies: ["NexDev"]),
    ],
    swiftLanguageModes: [.v5]
)
