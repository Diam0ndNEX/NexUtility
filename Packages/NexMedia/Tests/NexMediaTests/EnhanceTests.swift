import Foundation
import Testing
import CoreGraphics
import Compression
import CoreImage
import NexCore
@testable import NexMedia

@Suite struct TilerTests {
    @Test func tilesCoverImageExactlyOnce() {
        let tiles = Tiler.tiles(width: 1000, height: 333, tile: 128, overlap: 16)
        let area = tiles.reduce(0) { $0 + Int($1.inner.width * $1.inner.height) }
        #expect(area == 1000 * 333)
        for t in tiles {
            #expect(t.padded.contains(t.inner))
            #expect(t.padded.width <= 128 && t.padded.height <= 128)
            #expect(t.padded.minX >= 0 && t.padded.maxX <= 1000 && t.padded.maxY <= 333)
        }
    }

    @Test func identityRoundTrip() throws {
        let image = Fixture.image(width: 300, height: 200)
        var calls = 0
        let out = try Tiler.process(image, tile: 64, overlap: 8, scale: 1, progress: { _ in }) { tile in
            calls += 1
            #expect(tile.width == 64 && tile.height == 64)
            return tile
        }
        #expect(calls == Tiler.tiles(width: 300, height: 200, tile: 64, overlap: 8).count)
        let a = Fixture.pixels(image), b = Fixture.pixels(out)
        var worst = 0
        for i in 0..<a.count { worst = max(worst, abs(Int(a[i]) - Int(b[i]))) }
        #expect(worst <= 3, "tiles must land where they came from (max diff \(worst))")
    }

    @Test func scaledTilesKeepLayout() throws {
        // Left half red, right half blue: the 2× result must keep that split.
        let image = try ImageOps.draw(width: 120, height: 90) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 60, height: 90))
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 60, y: 0, width: 60, height: 90))
        }
        let out = try Tiler.process(image, tile: 48, overlap: 4, scale: 2, progress: { _ in }) { tile in
            try ImageOps.resize(tile, .exact(width: 96, height: 96, mode: .stretch), allowUpscale: true)
        }
        #expect(out.width == 240 && out.height == 180)
        let px = Fixture.pixels(out)
        func at(_ x: Int, _ y: Int) -> (Int, Int) { let o = (y * 240 + x) * 4; return (Int(px[o]), Int(px[o + 2])) }
        #expect(at(30, 20).0 > 200 && at(30, 160).0 > 200)
        #expect(at(210, 20).1 > 200 && at(210, 160).1 > 200)
    }
}

@Suite struct EnhanceTests {
    @Test func labRoundTrip() {
        for (r, g, b) in [(Float(0.2), Float(0.5), Float(0.8)), (1, 1, 1), (0, 0, 0), (0.9, 0.1, 0.3)] {
            let (l, a, bb) = LabColor.toLab(r, g, b)
            let (r2, g2, b2) = LabColor.toRGB(l, a, bb)
            #expect(abs(r - r2) < 0.01 && abs(g - g2) < 0.01 && abs(b - b2) < 0.01)
        }
    }

    @Test func combineWithNeutralColourKeepsGray() throws {
        let image = Fixture.image(width: 64, height: 48)
        let out = try Enhancer.combine(image, ab: [Float](repeating: 0, count: 2 * 16 * 16), abWidth: 16, abHeight: 16, saturation: 1)
        let px = Fixture.pixels(out)
        for i in stride(from: 0, to: px.count, by: 4) {
            #expect(abs(Int(px[i]) - Int(px[i + 1])) <= 2 && abs(Int(px[i + 1]) - Int(px[i + 2])) <= 2)
        }
        #expect(Enhancer.isGrayscale(out))
        #expect(!Enhancer.isGrayscale(image))
    }

    @Test func upscaleTargetsAreCapped() {
        let t = EnhanceOperation.UpscaleTarget.self
        #expect(t.x2.size(for: CGSize(width: 1000, height: 500)) == CGSize(width: 2000, height: 1000))
        #expect(t.uhd8K.size(for: CGSize(width: 1920, height: 1080)) == CGSize(width: 7680, height: 4320))
        #expect(t.x4.size(for: CGSize(width: 4000, height: 3000)).width == 8192)
    }

    @Test(arguments: [EnhanceOperation.Mode.auto, .restore, .denoise, .sharpen])
    func filtersKeepSize(mode: EnhanceOperation.Mode) async throws {
        let url = try Fixture.file(Fixture.image(width: 320, height: 240), .jpeg)
        var o = EnhanceOperation.Options()
        o.mode = mode
        o.strength = 0.8
        let results = try await EnhanceOperation(urls: [url], outputFolder: Fixture.outputFolder()).run(options: o, context: Fixture.context())
        #expect(results.count == 1)
        #expect(results[0].width == 320 && results[0].height == 240)
        #expect(results[0].output.pathExtension == "jpg")
    }

    @Test func standardUpscaleWithoutModel() async throws {
        let url = try Fixture.file(Fixture.image(width: 200, height: 100), .png)
        var o = EnhanceOperation.Options()
        o.mode = .upscale
        o.upscale = .x2
        o.useAI = false
        let r = try await EnhanceOperation(urls: [url], outputFolder: Fixture.outputFolder()).run(options: o, context: Fixture.context())
        #expect(r[0].width == 400 && r[0].height == 200)
        #expect(r[0].note == "Standard")
        #expect(r[0].output.pathExtension == "png")
    }

    @Test func colorizeNeedsModel() async throws {
        guard !ModelStore.isInstalled(.colorizer) else { return }
        let url = try Fixture.file(Fixture.image(width: 64, height: 64), .jpeg)
        var o = EnhanceOperation.Options()
        o.mode = .colorize
        await #expect(throws: JobFailure.self) {
            _ = try await EnhanceOperation(urls: [url], outputFolder: Fixture.outputFolder()).run(options: o, context: Fixture.context())
        }
    }

    @Test func modelPackageIsFound() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pkg-\(UUID().uuidString)")
        let pkg = dir.appendingPathComponent("Inner/Model.mlpackage/Data", isDirectory: true)
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        #expect(ModelStore.findPackage(in: dir)?.lastPathComponent == "Model.mlpackage")
        let file = dir.appendingPathComponent("x.bin")
        try Data("abc".utf8).write(to: file)
        #expect(try ModelStore.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}

@Suite struct ZipExtractTests {
    /// Builds a small zip by hand (CRC left 0: the extractor doesn't check it).
    static func makeZip(_ entries: [(String, Data, deflate: Bool)]) throws -> URL {
        var body = Data(), directory = Data(), zip = Data()
        func u16(_ d: inout Data, _ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        func u32(_ d: inout Data, _ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        for (name, content, deflate) in entries {
            var stored = content
            if deflate {
                var packed = Data()
                let filter = try OutputFilter(.compress, using: .zlib) { if let d = $0 { packed.append(d) } }
                try filter.write(content)
                try filter.finalize()
                stored = packed
            }
            let offset = body.count
            let nameData = Data(name.utf8)
            let method = deflate ? 8 : 0
            // Local header: signature, version, flags, method, time, date, crc, sizes, name length, extra length.
            u32(&body, 0x04034b50)
            for v in [20, 0, method, 0, 0] { u16(&body, v) }
            for v in [0, stored.count, content.count] { u32(&body, v) }
            u16(&body, nameData.count); u16(&body, 0)
            body.append(nameData); body.append(stored)
            // Central directory entry.
            u32(&directory, 0x02014b50)
            for v in [20, 20, 0, method, 0, 0] { u16(&directory, v) }
            for v in [0, stored.count, content.count] { u32(&directory, v) }
            for v in [nameData.count, 0, 0, 0, 0] { u16(&directory, v) }
            u32(&directory, 0); u32(&directory, offset)
            directory.append(nameData)
        }
        zip.append(body); zip.append(directory)
        u32(&zip, 0x06054b50)
        for v in [0, 0, entries.count, entries.count] { u16(&zip, v) }
        u32(&zip, directory.count); u32(&zip, body.count); u16(&zip, 0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).zip")
        try zip.write(to: url)
        return url
    }

    @Test func extractsStoredAndDeflated() throws {
        let text = Data(String(repeating: "NexUtility model weights ", count: 4000).utf8)
        let zip = try Self.makeZip([("a.mlpackage/", Data(), false),
                                    ("a.mlpackage/Manifest.json", Data("{}".utf8), false),
                                    ("a.mlpackage/Data/weights.bin", text, true)])
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("unzip-\(UUID().uuidString)")
        try ZipExtract.extract(zip, to: dest)
        #expect(try Data(contentsOf: dest.appendingPathComponent("a.mlpackage/Manifest.json")) == Data("{}".utf8))
        #expect(try Data(contentsOf: dest.appendingPathComponent("a.mlpackage/Data/weights.bin")) == text)
    }

    @Test func refusesPathEscape() throws {
        let zip = try Self.makeZip([("../evil.txt", Data("x".utf8), false)])
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("unzip-\(UUID().uuidString)")
        #expect(throws: JobFailure.self) { try ZipExtract.extract(zip, to: dest) }
    }
}

@Suite struct PhotoCleanerTests {
    @Test func groupsChainsOfNeighbours() {
        // Values close to each other (within 1) form groups; 10 and 20 stand alone.
        let values = [1.0, 1.5, 2.2, 10, 20, 20.5]
        let groups = SimilarGrouper.group(count: values.count, window: 3) { abs(values[$0] - values[$1]) <= 1 }
        #expect(groups == [[0, 1, 2], [4, 5]])
    }

    @Test func blurMeterRanksSharpAboveBlurred() throws {
        let sharp = Fixture.image(width: 400, height: 300)
        let blurred = try CIKit.render(CIKit.blurred(CIImage(cgImage: sharp), radius: 6).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300)))
        let a = BlurMeter.score(sharp), b = BlurMeter.score(blurred)
        #expect(a > b * 3, "sharp \(a) vs blurred \(b)")
    }
}
