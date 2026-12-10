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
    ],
    targets: [
        .target(name: "NexDev", dependencies: ["NexCore", "NexUI"]),
        .testTarget(name: "NexDevTests", dependencies: ["NexDev"]),
    ],
    swiftLanguageModes: [.v5]
)
