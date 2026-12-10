// swift-tools-version: 6.0
// NexDocs: one feature group of NexUtility. Add tools under Sources/NexDocs/ and list them in NexDocsModule.swift.
// Third-party libraries for this group go in this file only (see docs/CONTRIBUTING.md).
import PackageDescription

let package = Package(
    name: "NexDocs",
    platforms: [.iOS("27.0")],
    products: [.library(name: "NexDocs", targets: ["NexDocs"])],
    dependencies: [
        .package(path: "../NexCore"),
        .package(path: "../NexUI"),
    ],
    targets: [
        .target(name: "NexDocs", dependencies: ["NexCore", "NexUI"]),
        .testTarget(name: "NexDocsTests", dependencies: ["NexDocs"]),
    ],
    swiftLanguageModes: [.v5]
)
