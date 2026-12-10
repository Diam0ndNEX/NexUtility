// swift-tools-version: 6.0
// NexDevice: one feature group of NexUtility. Add tools under Sources/NexDevice/ and list them in NexDeviceModule.swift.
// Third-party libraries for this group go in this file only (see docs/CONTRIBUTING.md).
import PackageDescription

let package = Package(
    name: "NexDevice",
    platforms: [.iOS("27.0")],
    products: [.library(name: "NexDevice", targets: ["NexDevice"])],
    dependencies: [
        .package(path: "../NexCore"),
        .package(path: "../NexUI"),
    ],
    targets: [
        .target(name: "NexDevice", dependencies: ["NexCore", "NexUI"]),
        .testTarget(name: "NexDeviceTests", dependencies: ["NexDevice"]),
    ],
    swiftLanguageModes: [.v5]
)
