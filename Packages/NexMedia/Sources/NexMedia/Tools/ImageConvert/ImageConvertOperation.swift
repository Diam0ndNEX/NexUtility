import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import NexCore

public enum ColorProfileOption: String, CaseIterable, Codable, Sendable, Identifiable {
    case keep, sRGB, displayP3
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .keep: "Keep"
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        }
    }
}

/// One converted file.
public struct ImageResult: Sendable, Identifiable, Hashable {
    public var id: URL { output }
    public let sourceName: String
    public let output: URL
    public let inputBytes: Int64
    public let outputBytes: Int64
    public let width: Int
    public let height: Int
    public var note: String? = nil

    /// Positive = smaller than the original.
    public var savedFraction: Double {
        inputBytes > 0 ? 1 - Double(outputBytes) / Double(inputBytes) : 0
    }
}

/// The converter and compressor engine, shared by Convert, Resize and other tools.
public struct ImageConvertOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        /// nil = same format as each input (when writable, else JPG).
        public var format: ImageFormat? = .jpeg
        public var quality: Double = 0.82
        /// Land under this size (KB). Lossy formats search the quality, then shrink the pixels if needed.
        public var targetKB: Int? = nil
        public var resize: ResizeSpec = .none
        public var allowUpscale = false
        /// Background for formats without transparency and for padding.
        public var background = "#FFFFFF"
        public var padTransparent = true
        public var metadata: MetadataPolicy = .stripLocation
        public var colorProfile: ColorProfileOption = .keep
        public var progressive = false
        public var lossless = false
        public var sharpen = false
        public var keepAnimation = true
        public var nameTemplate = "{name}"
        public var dpi: Double? = nil
        public var outputSubfolder = "Converted"
        public init() {}
    }

    public let items: [ImageItem]
    public let toolID: String
    /// Folder results are committed to; nil = MediaOutput.folder(options.outputSubfolder).
    public let outputFolder: URL?

    public init(items: [ImageItem], toolID: String = ImageConvertTool.id, outputFolder: URL? = nil) {
        self.items = items; self.toolID = toolID; self.outputFolder = outputFolder
    }

    public func run(options: Options, context: JobContext) async throws -> [ImageResult] {
        guard !items.isEmpty else { throw JobFailure("Choose at least one image.") }
        let folder = outputFolder ?? MediaOutput.folder(options.outputSubfolder)
        var results: [ImageResult] = []
        var failures: [String] = []
        for (i, item) in items.enumerated() {
            try context.checkCancellation()
            context.report(Double(i) / Double(items.count), item.displayName)
            do {
                let r = try autoreleasepool { try Self.convert(item, index: i + 1, options: options, context: context, folder: folder) }
                results.append(r)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append("\(item.displayName): \(error.localizedDescription)")
                NexLog.error("image-convert", "\(item.displayName): \(error.localizedDescription)")
            }
        }
        if results.isEmpty, let first = failures.first { throw JobFailure(first) }
        if !failures.isEmpty, var last = results.popLast() {
            last.note = "\(failures.count) file\(failures.count == 1 ? "" : "s") failed: " + failures.prefix(3).joined(separator: "; ")
            results.append(last)
        }
        return results
    }

    static func outputFormat(for item: ImageItem, options: Options) -> ImageFormat {
        if let f = options.format { return f }
        if item.page == nil, let f = ImageFormat(url: item.url), f.isWritable, f != .pdf { return f }
        return .jpeg
    }

    static func convert(_ item: ImageItem, index: Int, options: Options, context: JobContext, folder: URL) throws -> ImageResult {
        let format = outputFormat(for: item, options: options)
        guard format.isWritable else { throw JobFailure("This device can't write \(format.title).") }
        let inputBytes = MediaOutput.fileSize(item.url)
        let props = item.properties()
        let metadata = format.supportsMetadata ? ImageMetadata.carried(props, policy: options.metadata) : [:]

        // Animated input to an animated format keeps every frame.
        if options.keepAnimation, item.page == nil, [.gif, .webp, .png].contains(format),
           ImageIOKit.frameCount(url: item.url) > 1 {
            let data = try SecurityScoped.access(item.url) { try encodeAnimated(item.url, format: format, options: options) }
            return try finish(data, item: item, index: index, format: format, size: data.size, inputBytes: inputBytes,
                              options: options, context: context, folder: folder)
        }

        let image = try prepare(item, format: format, options: options)
        let encode: (CGImage, Double) throws -> Data = { img, q in
            try ImageIOKit.encode(img, as: format, options: .init(quality: q, lossless: options.lossless, progressive: options.progressive,
                                                                  metadata: metadata, dpi: options.dpi ?? 72))
        }
        let data: Data
        let finalImage: CGImage
        if let kb = options.targetKB, kb > 0 {
            let fitted = try fitToSize(image, targetBytes: kb * 1024, format: format, quality: options.quality,
                                       context: context, encode: encode)
            data = fitted.0
            finalImage = fitted.1
        } else {
            data = try encode(image, options.quality)
            finalImage = image
        }
        return try finish(data, item: item, index: index, format: format, size: (finalImage.width, finalImage.height),
                          inputBytes: inputBytes, options: options, context: context, folder: folder)
    }

    private static func finish(_ data: Data, item: ImageItem, index: Int, format: ImageFormat, size: (Int, Int), inputBytes: Int64,
                               options: Options, context: JobContext, folder: URL) throws -> ImageResult {
        let name = MediaOutput.fileName(template: options.nameTemplate, original: item.page == nil ? item.url
                                        : item.url.deletingLastPathComponent().appendingPathComponent(item.displayName),
                                        index: index, width: size.0, height: size.1, ext: format.fileExtension)
        let temp = context.workspace.appendingPathComponent(UUID().uuidString + "." + format.fileExtension)
        try data.write(to: temp, options: .atomic)
        let out = try MediaOutput.withAccess(folder) { try context.commit(temp, to: folder, name: name) }
        return ImageResult(sourceName: item.url.lastPathComponent + (item.page.map { " p\($0)" } ?? ""), output: out,
                           inputBytes: inputBytes, outputBytes: Int64(data.count), width: size.0, height: size.1)
    }

    /// Decode (downsampled when shrinking), resize, sharpen, colour profile, flatten.
    public static func prepare(_ item: ImageItem, format: ImageFormat, options: Options) throws -> CGImage {
        let full = item.size()
        let layout = options.resize.layout(for: full, allowUpscale: options.allowUpscale)
        let scale = full.width > 0 ? layout.drawRect.width / full.width : 1
        let longest = max(full.width, full.height)
        // Decode at twice the final size at most, then resample with high quality.
        let decodeMax: Int? = scale < 0.5 && longest > 0 ? Int((longest * scale * 2).rounded(.up)) : nil
        var image = try item.load(maxPixel: decodeMax)
        let bg = ImageOps.cgColor(hex: options.background)
        let padColor: CGColor? = {
            if case .exact(_, _, .pad) = options.resize {
                return options.padTransparent && format.supportsAlpha ? nil : bg
            }
            return nil
        }()
        let targetSpace: CGColorSpace? = {
            switch options.colorProfile {
            case .keep: return nil
            case .sRGB: return ImageIOKit.sRGB
            case .displayP3: return ImageIOKit.displayP3
            }
        }()
        if options.resize != .none {
            image = try ImageOps.resize(image, options.resize, background: padColor, space: targetSpace, allowUpscale: options.allowUpscale)
            if options.sharpen && scale < 0.95 { image = try CIKit.sharpen(image, amount: 0.4) }
        } else if options.sharpen {
            image = try CIKit.sharpen(image, amount: 0.4)
        }
        if let targetSpace { image = try ImageOps.convert(image, to: targetSpace) }
        if !format.supportsAlpha { image = try ImageOps.flatten(image, background: bg) }
        return image
    }

    /// Finds the best quality under `targetBytes`; shrinks the image when even the lowest quality is too big.
    static func fitToSize(_ image: CGImage, targetBytes: Int, format: ImageFormat, quality: Double, context: JobContext,
                          encode: (CGImage, Double) throws -> Data) throws -> (Data, CGImage) {
        var current = image
        for _ in 0..<8 {
            try context.checkCancellation()
            if format.isLossy {
                var lo = 0.02, hi = min(max(quality, 0.05), 1.0)
                if let top = try? encode(current, hi), top.count <= targetBytes { return (top, current) }
                var best: Data?
                for _ in 0..<7 {
                    let mid = (lo + hi) / 2
                    let d = try encode(current, mid)
                    if d.count <= targetBytes { best = d; lo = mid } else { hi = mid }
                }
                if let best { return (best, current) }
                let smallest = try encode(current, 0.02)
                if smallest.count <= targetBytes { return (smallest, current) }
                current = try shrink(current, ratio: Double(targetBytes) / Double(smallest.count))
            } else {
                let d = try encode(current, 1)
                if d.count <= targetBytes { return (d, current) }
                current = try shrink(current, ratio: Double(targetBytes) / Double(d.count))
            }
        }
        throw JobFailure("Could not get under \(ByteFormat.string(Int64(targetBytes))). Try a lossy format or a larger target.")
    }

    static func shrink(_ image: CGImage, ratio: Double) throws -> CGImage {
        let f = min(0.9, max(0.2, ratio.squareRoot() * 0.95))
        let w = max(16, Int(Double(image.width) * f)), h = max(16, Int(Double(image.height) * f))
        return try ImageOps.resize(image, .exact(width: w, height: h, mode: .stretch))
    }

    /// Re-encodes every frame of an animated image.
    static func encodeAnimated(_ url: URL, format: ImageFormat, options: Options) throws -> Data {
        let src = try ImageIOKit.source(url)
        let count = min(CGImageSourceGetCount(src), 1000)
        var frames: [CGImage] = []
        var delays: [Double] = []
        let bg = ImageOps.cgColor(hex: options.background)
        for i in 0..<count {
            var frame = try ImageIOKit.image(src, index: i)
            if options.resize != .none { frame = try ImageOps.resize(frame, options.resize, background: nil, allowUpscale: options.allowUpscale) }
            if !format.supportsAlpha { frame = try ImageOps.flatten(frame, background: bg) }
            frames.append(frame)
            delays.append(ImageIOKit.frameDelay(src, index: i))
        }
        let loop: Int = {
            let p = ImageIOKit.properties(src)
            if let g = p[kCGImagePropertyGIFDictionary as String] as? [String: Any], let n = g[kCGImagePropertyGIFLoopCount as String] as? Int { return n }
            return 0
        }()
        switch format {
        case .webp:
            return try WebPCodec.encodeAnimation(frames, delays: delays, loopCount: loop, quality: options.quality, lossless: options.lossless)
        default:
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + format.fileExtension)
            defer { try? FileManager.default.removeItem(at: tmp) }
            try ImageIOKit.writeAnimation(frames, delays: delays, loopCount: loop, to: tmp,
                                          typeIdentifier: format == .png ? UTType.png.identifier : UTType.gif.identifier)
            return try Data(contentsOf: tmp)
        }
    }
}

private extension Data {
    /// Placeholder size for animated output (frames keep their own size).
    var size: (Int, Int) {
        guard let src = CGImageSourceCreateWithData(self as CFData, nil) else { return (0, 0) }
        let s = ImageIOKit.orientedSize(src)
        return (Int(s.width), Int(s.height))
    }
}
