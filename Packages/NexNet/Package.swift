// swift-tools-version: 6.0
// NexNet: one feature group of NexUtility. Add tools under Sources/NexNet/ and list them in NexNetModule.swift.
// Third-party libraries for this group go in this file only (see docs/CONTRIBUTING.md).
import PackageDescription

let package = Package(
    name: "NexNet",
    platforms: [.iOS("27.0")],
    products: [.library(name: "NexNet", targets: ["NexNet"])],
    dependencies: [
        .package(path: "../NexCore"),
        .package(path: "../NexUI"),
    ],
    targets: [
        .target(name: "NexNet", dependencies: ["NexCore", "NexUI"]),
        .testTarget(name: "NexNetTests", dependencies: ["NexNet"]),
    ],
    swiftLanguageModes: [.v5]
)
