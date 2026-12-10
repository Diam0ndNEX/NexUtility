// swift-tools-version: 6.0
// NexCore: UI-free foundation shared by the app, its extensions and every feature package.
// Job engine, tool metadata and search, record stores (favorites, recents, history, presets), paths, settings keys.
import PackageDescription

let package = Package(
    name: "NexCore",
    platforms: [.iOS("27.0"), .macOS("15.0")],
    products: [.library(name: "NexCore", targets: ["NexCore"])],
    targets: [
        .target(name: "NexCore"),
        .testTarget(name: "NexCoreTests", dependencies: ["NexCore"]),
    ],
    swiftLanguageModes: [.v5]
)
