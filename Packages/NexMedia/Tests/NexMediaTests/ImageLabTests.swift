import Foundation
import Testing
import CoreGraphics
import ImageIO
import NexCore
@testable import NexMedia

/// Test fixtures drawn in code (no binary files in the repo).
enum Fixture {
    static func image(width: Int = 640, height: Int = 480, alpha: Bool = false, seed: Int = 1) -> CGImage {
        let ctx = ImageOps.context(width: width, height: height)!
        if !alpha {
            ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.7, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        var rng = SeededRandom(seed: UInt64(seed))
        for _ in 0..<40 {
            ctx.setFillColor(CGColor(srgbRed: rng.unit(), green: rng.unit(), blue: rng.unit(), alpha: 1))
            ctx.fill(CGRect(x: rng.unit() * Double(width), y: rng.unit() * Double(height),
                            width: 20 + rng.unit() * Double(width) / 3, height: 20 + rng.unit() * Double(height) / 3))
        }
        return ctx.makeImage()!
    }

    static func file(_ image: CGImage, _ format: ImageFormat, metadata: [String: Any] = [:]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NexMediaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("fixture.\(format.fileExtension)")
        try ImageIOKit.encode(image, as: format, options: .init(quality: 0.9, metadata: metadata)).write(to: url)
        return url
    }

    static func context() -> JobContext {
        let ws = FileManager.default.temporaryDirectory.appendingPathComponent("NexMediaJob-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        return JobContext(workspace: ws) { _ in }
    }

    static func outputFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("NexMediaOut-\(UUID().uuidString)", isDirectory: true)
    }

    /// RGBA8 pixels in sRGB.
    static func pixels(_ image: CGImage) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: image.width * image.height * 4)
        buf.withUnsafeMutableBytes { p in
            let ctx = CGContext(data: p.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: ImageIOKit.sRGB,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return buf
    }

    static let gpsAndCamera: [String: Any] = [
        kCGImagePropertyGPSDictionary as String: [
            kCGImagePropertyGPSLatitude as String: 48.2082, kCGImagePropertyGPSLatitudeRef as String: "N",
            kCGImagePropertyGPSLongitude as String: 16.3738, kCGImagePropertyGPSLongitudeRef as String: "E",
        ],
        kCGImagePropertyTIFFDictionary as String: [
            kCGImagePropertyTIFFMake as String: "Apple", kCGImagePropertyTIFFModel as String: "iPhone 17 Pro Max",
        ],
        kCGImagePropertyExifDictionary as String: [
            kCGImagePropertyExifDateTimeOriginal as String: "2026:12:10 10:00:00",
            kCGImagePropertyExifLensModel as String: "Test lens",
        ],
    ]
}

/// Small deterministic generator for fixtures.
struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        var z = state
        z = (z ^ (z >> 33)) &* 0xff51afd7ed558ccd
        return z ^ (z >> 33)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

@Suite struct ResizeSpecTests {
    let src = CGSize(width: 4000, height: 3000)

    @Test func longestSideNeverUpscales() {
        #expect(ResizeSpec.longestSide(1600).layout(for: src).canvas == CGSize(width: 1600, height: 1200))
        #expect(ResizeSpec.longestSide(8000).layout(for: src).canvas == src)
        #expect(ResizeSpec.longestSide(8000).layout(for: src, allowUpscale: true).canvas == CGSize(width: 8000, height: 6000))
    }

    @Test func exactModes() {
        let fill = ResizeSpec.exact(width: 1000, height: 1000, mode: .fill).layout(for: src)
        #expect(fill.canvas == CGSize(width: 1000, height: 1000))
        #expect(abs(fill.drawRect.height - 1000) < 0.5 && fill.drawRect.width > 1000)
        let pad = ResizeSpec.exact(width: 1000, height: 1000, mode: .pad).layout(for: src)
        #expect(pad.canvas == CGSize(width: 1000, height: 1000))
        #expect(abs(pad.drawRect.width - 1000) < 0.5 && abs(pad.drawRect.minY - 125) < 0.5)
        #expect(ResizeSpec.exact(width: 1000, height: 1000, mode: .fit).layout(for: src).canvas == CGSize(width: 1000, height: 750))
    }

    @Test func percentAndMegapixels() {
        #expect(ResizeSpec.percent(25).layout(for: src).canvas == CGSize(width: 1000, height: 750))
        let mp = ResizeSpec.megapixels(3).layout(for: src).canvas
        #expect(abs(mp.width * mp.height - 3_000_000) < 10_000)
    }
}

@Suite struct ImageConvertTests {
    private func convert(_ urls: [URL], _ configure: (inout ImageConvertOperation.Options) -> Void) async throws -> [ImageResult] {
        var o = ImageConvertOperation.Options()
        configure(&o)
        return try await ImageConvertOperation(items: ImageItem.expand(urls), outputFolder: Fixture.outputFolder())
            .run(options: o, context: Fixture.context())
    }

    @Test func pngWithAlphaToJpegIsFlattenedAndResized() async throws {
        let url = try Fixture.file(Fixture.image(width: 800, height: 600, alpha: true), .png)
        let r = try await convert([url]) { $0.format = .jpeg; $0.resize = .width(400); $0.background = "#FF0000" }
        let out = try #require(r.first)
        #expect(out.output.pathExtension == "jpg")
        #expect(out.width == 400 && out.height == 300)
        let img = try ImageIOKit.image(url: out.output)
        #expect(!ImageOps.hasAlpha(img) || Fixture.pixels(img)[3] == 255)
    }

    @Test func everyWritableFormatRoundTrips() async throws {
        let url = try Fixture.file(Fixture.image(width: 320, height: 200), .png)
        for format in ImageFormat.writable {
            let r = try await convert([url]) { $0.format = format }
            let out = try #require(r.first, "\(format)")
            if format == .pdf {
                #expect(out.outputBytes > 0)
                continue
            }
            let size = ImageIOKit.orientedSize(url: out.output)
            #expect(size == CGSize(width: 320, height: 200), "\(format.title) wrote \(size)")
        }
    }

    @Test func webpLosslessKeepsPixels() throws {
        let image = Fixture.image(width: 64, height: 48)
        let data = try WebPCodec.encode(image, quality: 1, lossless: true)
        let decoded = try ImageIOKit.image(try ImageIOKit.source(data))
        #expect(Fixture.pixels(decoded) == Fixture.pixels(image))
    }

    @Test func targetSizeLandsUnderTheLimit() async throws {
        let url = try Fixture.file(Fixture.image(width: 2400, height: 1800, seed: 7), .png)
        let r = try await convert([url]) { $0.format = .jpeg; $0.targetKB = 60 }
        let out = try #require(r.first)
        #expect(out.outputBytes <= 60 * 1024)
        #expect(out.outputBytes > 20 * 1024, "quality search should use most of the budget, got \(out.outputBytes)")
    }

    @Test func pngTargetSizeShrinksPixels() async throws {
        let url = try Fixture.file(Fixture.image(width: 1600, height: 1200, seed: 3), .png)
        let r = try await convert([url]) { $0.format = .png; $0.targetKB = 20 }
        let out = try #require(r.first)
        #expect(out.outputBytes <= 20 * 1024 && out.width < 1600)
    }

    @Test func metadataPolicyIsApplied() async throws {
        let url = try Fixture.file(Fixture.image(), .jpeg, metadata: Fixture.gpsAndCamera)
        #expect(ImageMetadata.coordinate(ImageIOKit.properties(url: url)) != nil)
        let kept = try await convert([url]) { $0.metadata = .keep }
        #expect(ImageMetadata.coordinate(ImageIOKit.properties(url: kept[0].output)) != nil)
        let clean = try await convert([url]) { $0.metadata = .stripPrivate }
        #expect(ImageMetadata.leftovers(ImageIOKit.properties(url: clean[0].output), policy: .stripPrivate).isEmpty)
    }

    @Test func animatedGifKeepsFrames() async throws {
        let frames = (0..<5).map { Fixture.image(width: 120, height: 80, seed: $0) }
        let dir = Fixture.outputFolder()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let gif = dir.appendingPathComponent("anim.gif")
        try ImageIOKit.writeAnimation(frames, delays: Array(repeating: 0.1, count: 5), loopCount: 0, to: gif,
                                      typeIdentifier: ImageFormat.gif.typeIdentifier)
        let r = try await convert([gif]) { $0.format = .gif; $0.resize = .width(60) }
        #expect(ImageIOKit.frameCount(url: r[0].output) == 5)
        let w = try await convert([gif]) { $0.format = .webp }
        #expect(ImageIOKit.frameCount(url: w[0].output) == 5)
    }

    @Test func namingTemplate() {
        let name = MediaOutput.fileName(template: "{name}-{n} {w}x{h}", original: URL(fileURLWithPath: "/a/IMG_1.HEIC"),
                                        index: 3, width: 10, height: 20, ext: "jpg")
        #expect(name == "IMG_1-3 10x20.jpg")
        #expect(MediaOutput.fileName(template: "a/b", original: URL(fileURLWithPath: "/x.png"), index: 1, ext: "png") == "a-b.png")
    }

    @Test func emptyInputFails() async {
        await #expect(throws: JobFailure.self) {
            _ = try await ImageConvertOperation(items: []).run(options: .init(), context: Fixture.context())
        }
    }
}

@Suite struct ImageMetadataTests {
    @Test func stripKeepsPixelsAndRemovesPrivateData() throws {
        let image = Fixture.image()
        let url = try Fixture.file(image, .jpeg, metadata: Fixture.gpsAndCamera)
        let dst = url.deletingLastPathComponent().appendingPathComponent("clean.jpg")
        var changes = ImageMetadata.Changes()
        changes.policy = .stripAll
        let method = try ImageMetadata.write(url, to: dst, changes: changes)
        let props = ImageIOKit.properties(url: dst)
        #expect(ImageMetadata.leftovers(props, policy: .stripAll).isEmpty, "\(ImageMetadata.leftovers(props, policy: .stripAll))")
        if method == .lossless {
            #expect(Fixture.pixels(try ImageIOKit.image(url: dst)) == Fixture.pixels(try ImageIOKit.image(url: url)))
        }
    }

    @Test func locationOnlyKeepsCamera() throws {
        let url = try Fixture.file(Fixture.image(), .jpeg, metadata: Fixture.gpsAndCamera)
        let dst = url.deletingLastPathComponent().appendingPathComponent("noloc.jpg")
        var changes = ImageMetadata.Changes()
        changes.policy = .stripLocation
        try ImageMetadata.write(url, to: dst, changes: changes)
        let props = ImageIOKit.properties(url: dst)
        #expect(ImageMetadata.coordinate(props) == nil)
        #expect((props[kCGImagePropertyTIFFDictionary as String] as? [String: Any])?[kCGImagePropertyTIFFModel as String] as? String == "iPhone 17 Pro Max")
    }

    @Test func batchTimeShiftIsExact() throws {
        #expect(ImageMetadata.shift(exif: "2026:12:10 23:30:00", by: 3600) == "2026:12:11 00:30:00")
        #expect(ImageMetadata.shift(exif: "2024:03:01 00:00:00", by: -86400) == "2024:02:29 00:00:00")
        let url = try Fixture.file(Fixture.image(), .jpeg, metadata: Fixture.gpsAndCamera)
        let dst = url.deletingLastPathComponent().appendingPathComponent("shift.jpg")
        var changes = ImageMetadata.Changes()
        changes.shiftSeconds = -2 * 3600
        try ImageMetadata.write(url, to: dst, changes: changes)
        let exif = ImageIOKit.properties(url: dst)[kCGImagePropertyExifDictionary as String] as? [String: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String == "2026:12:10 08:00:00")
    }

    @Test func setLocationAndTitle() throws {
        let url = try Fixture.file(Fixture.image(), .jpeg)
        let dst = url.deletingLastPathComponent().appendingPathComponent("loc.jpg")
        var changes = ImageMetadata.Changes()
        changes.location = .init(latitude: -33.8568, longitude: 151.2153)
        changes.title = "Opera"
        try ImageMetadata.write(url, to: dst, changes: changes)
        let props = ImageIOKit.properties(url: dst)
        let c = try #require(ImageMetadata.coordinate(props))
        #expect(abs(c.latitude + 33.8568) < 0.0001 && abs(c.longitude - 151.2153) < 0.0001)
    }
}
