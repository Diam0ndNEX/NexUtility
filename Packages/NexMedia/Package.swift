// swift-tools-version: 6.0
// NexMedia: one feature group of NexUtility. Add tools under Sources/NexMedia/ and list them in NexMediaModule.swift.
// Third-party libraries for this group go in this file only (see docs/CONTRIBUTING.md).
import PackageDescription

let package = Package(
    name: "NexMedia",
    platforms: [.iOS("27.0")],
    products: [.library(name: "NexMedia", targets: ["NexMedia"])],
    dependencies: [
        .package(path: "../NexCore"),
        .package(path: "../NexUI"),
        // WebP encoding (ImageIO only decodes WebP). BSD licence.
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", from: "1.5.0"),
    ],
    targets: [
        .target(name: "NexMedia", dependencies: ["NexCore", "NexUI", .product(name: "libwebp", package: "libwebp-Xcode")]),
        .testTarget(name: "NexMediaTests", dependencies: ["NexMedia"]),
    ],
    swiftLanguageModes: [.v5]
)
