// swift-tools-version: 6.0
// NexMedia: one feature group of NexUtility. Add tools under Sources/NexMedia/ and list them in NexMediaModule.swift.
// Third-party libraries for this group go in this file only (see docs/CONTRIBUTING.md).
import PackageDescription

// FFmpeg 8.1.3 (FFmpegKit "full" LGPL build: lame, opus, vorbis, vpx, dav1d...; no GPL parts), prebuilt dynamic
// XCFrameworks from github.com/sk3llo/ffmpeg_kit_flutter releases, pinned by checksum. Used only for formats Apple's
// frameworks can't read or write (MKV, WebM, OGG, Opus, MP3 output...). Source: see each framework's SOURCE file.
let ffmpegBase = "https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/8.1.3-full"
let ffmpegLibs: [(name: String, checksum: String)] = [
    ("ffmpegkit", "ac4de6e577aad3097dd7445c3141643c373eb45f177c5d2c19ade46bc49f11f4"),
    ("libavcodec", "404d33029e36b8fab94cb9ef8b99097a8a96834414ef71a2aefe8fe7ba38659a"),
    ("libavdevice", "1ed6a3a473f168de610199159b6869d89bbc74a95d75ae95c8035c501206e536"),
    ("libavfilter", "0bc887a5354cf1ef5adfc488af5ddcd0089ee3efb8715f9d755bb8e6b76fadd1"),
    ("libavformat", "d15057c35d2c08652e86745ac21c50848d0c4e0a5594ba00a1083053ba3f9af4"),
    ("libavutil", "4939cdec30b3f885b4cf9fb65ad5212ba2845d8a754589200b593c7e165c99fd"),
    ("libswresample", "8aa3009d38dc261b1d9194b98b779498e9cf6d5ed1ef0356342c1c1c17cf1a08"),
    ("libswscale", "bcec265fee70a457f801644e2b5a456ed9247620d03379b7c8bd542ecfb60d69"),
]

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
    targets: ffmpegLibs.map { .binaryTarget(name: $0.name, url: "\(ffmpegBase)/\($0.name).xcframework.zip", checksum: $0.checksum) } + [
        .target(
            name: "NexMedia",
            dependencies: ["NexCore", "NexUI", .product(name: "libwebp", package: "libwebp-Xcode")] + ffmpegLibs.map { .target(name: $0.name) },
            linkerSettings: [.linkedLibrary("z"), .linkedLibrary("bz2"), .linkedLibrary("c++"), .linkedLibrary("iconv"),
                             .linkedFramework("AudioToolbox"), .linkedFramework("CoreMedia"), .linkedFramework("VideoToolbox")]
        ),
        .testTarget(name: "NexMediaTests", dependencies: ["NexMedia"]),
    ],
    swiftLanguageModes: [.v5]
)
