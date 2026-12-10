// swift-tools-version: 6.0
// NexEveryday: one feature group of NexUtility. Add tools under Sources/NexEveryday/ and list them in NexEverydayModule.swift.
// Third-party libraries for this group go in this file only (see docs/CONTRIBUTING.md).
import PackageDescription

let package = Package(
    name: "NexEveryday",
    platforms: [.iOS("27.0")],
    products: [.library(name: "NexEveryday", targets: ["NexEveryday"])],
    dependencies: [
        .package(path: "../NexCore"),
        .package(path: "../NexUI"),
    ],
    targets: [
        .target(name: "NexEveryday", dependencies: ["NexCore", "NexUI"]),
        .testTarget(name: "NexEverydayTests", dependencies: ["NexEveryday"]),
    ],
    swiftLanguageModes: [.v5]
)
