// swift-tools-version: 6.0
// NexUI: shared SwiftUI layer. Tool descriptors and modules, theme, the tool scaffold, file intake and result views.
import PackageDescription

let package = Package(
    name: "NexUI",
    platforms: [.iOS("27.0")],
    products: [.library(name: "NexUI", targets: ["NexUI"])],
    dependencies: [.package(path: "../NexCore")],
    targets: [
        .target(name: "NexUI", dependencies: ["NexCore"]),
        .testTarget(name: "NexUITests", dependencies: ["NexUI"]),
    ],
    swiftLanguageModes: [.v5]
)
