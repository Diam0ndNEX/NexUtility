// swift-tools-version: 6.0
// NexArchive: one feature group of NexUtility. Add tools under Sources/NexArchive/ and list them in NexArchiveModule.swift.
// Third-party libraries for this group go in this file only (see docs/CONTRIBUTING.md).
import PackageDescription

let package = Package(
    name: "NexArchive",
    platforms: [.iOS("27.0")],
    products: [.library(name: "NexArchive", targets: ["NexArchive"])],
    dependencies: [
        .package(path: "../NexCore"),
        .package(path: "../NexUI"),
    ],
    targets: [
        .target(name: "NexArchive", dependencies: ["NexCore", "NexUI"]),
        .testTarget(name: "NexArchiveTests", dependencies: ["NexArchive"]),
    ],
    swiftLanguageModes: [.v5]
)
