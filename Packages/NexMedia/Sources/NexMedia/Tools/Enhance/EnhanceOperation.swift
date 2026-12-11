import Foundation
import CoreGraphics
import NexCore

/// Photo restore, denoise, sharpen, colorize and upscale, all on device.
public struct EnhanceOperation: ToolOperation {
    public enum Mode: String, CaseIterable, Codable, Sendable, Identifiable {
        case auto, restore, denoise, sharpen, colorize, upscale
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .auto: "Auto enhance"
            case .restore: "Restore old photo"
            case .denoise: "Denoise"
            case .sharpen: "Sharpen / deblur"
            case .colorize: "Colorize"
            case .upscale: "Upscale"
            }
        }
        public var symbol: String {
            switch self {
            case .auto: "wand.and.stars"
            case .restore: "photo.badge.checkmark"
            case .denoise: "aqi.medium"
            case .sharpen: "camera.filters"
            case .colorize: "paintpalette"
            case .upscale: "arrow.up.left.and.arrow.down.right"
            }
        }
        public var detail: String {
            switch self {
            case .auto: "Fixes exposure, colour and contrast, with light noise reduction and sharpening."
            case .restore: "Removes dust specks and thin scratches, reduces grain, fixes faded levels and sharpens. Can colorize black-and-white photos too."
            case .denoise: "Smooths grain and colour noise from high-ISO or night photos."
            case .sharpen: "Sharpens soft or slightly blurred photos. It can't fix strong motion blur."
            case .colorize: "Adds natural colours to black-and-white photos with the DDColor model."
            case .upscale: "Makes photos larger. With the Real-ESRGAN model it rebuilds detail; without it uses high-quality resampling."
            }
        }
        var suffix: String {
            switch self {
            case .auto: "enhanced"
            case .restore: "restored"
            case .denoise: "denoised"
            case .sharpen: "sharpened"
            case .colorize: "colorized"
            case .upscale: "upscaled"
            }
        }
        var usesStrength: Bool { self != .upscale && self != .colorize }
    }

    public enum UpscaleTarget: String, CaseIterable, Codable, Sendable, Identifiable {
        case x2, x4, uhd4K, uhd8K
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .x2: "2×"
            case .x4: "4×"
            case .uhd4K: "4K (3840 px)"
            case .uhd8K: "8K (7680 px)"
            }
        }
        /// Output size for an input size, capped at 8192 px on the long side.
        public func size(for input: CGSize) -> CGSize {
            let long = max(input.width, input.height)
            var factor: CGFloat
            switch self {
            case .x2: factor = 2
            case .x4: factor = 4
            case .uhd4K: factor = 3840 / long
            case .uhd8K: factor = 7680 / long
            }
            factor = min(factor, EnhanceOperation.maxSide / long)
            return CGSize(width: max(1, (input.width * factor).rounded()), height: max(1, (input.height * factor).rounded()))
        }
    }

    public struct Options: Codable, Sendable, Hashable {
        public var mode: Mode = .auto
        public var strength = 0.5
        public var upscale: UpscaleTarget = .x2
        /// Use the downloaded models when installed (upscale, colorize).
        public var useAI = true
        /// Restore: also colorize black-and-white photos when the colorizer is installed.
        public var colorizeRestored = false
        public var saturation = 1.0
        /// nil = same format as the original (JPG when it can't be written).
        public var format: ImageFormat? = nil
        public var quality = 0.92
        public init() {}
    }

    static let maxSide: CGFloat = 8192
    /// Largest photo the filters work on (keeps memory in check on iPhone).
    static let maxInput = 8192
    static let maxColorize = 4096

    public let urls: [URL]
    public let outputFolder: URL?
    public var toolID: String { EnhanceTool.id }
    public init(urls: [URL], outputFolder: URL? = nil) { self.urls = urls; self.outputFolder = outputFolder }

    public func run(options o: Options, context: JobContext) async throws -> [ImageResult] {
        guard !urls.isEmpty else { throw JobFailure("Choose at least one photo.") }
        if o.mode == .colorize && !ModelStore.isInstalled(.colorizer) {
            throw JobFailure("Colorize needs the DDColor model. Download it under Options › AI models.")
        }
        let folder = outputFolder ?? MediaOutput.folder("Enhanced")
        var results: [ImageResult] = []
        for (i, url) in urls.enumerated() {
            try context.checkCancellation()
            let share = 1 / Double(urls.count)
            let base = Double(i) * share
            context.report(base, url.lastPathComponent)
            let (image, note) = try SecurityScoped.access(url) {
                try Self.process(url, options: o) { p in
                    try context.checkCancellation()
                    context.report(base + p * share, "\(url.lastPathComponent): \(Int(p * 100))%")
                }
            }
            let format = Self.outputFormat(for: url, options: o)
            let data = try ImageIOKit.encode(image, as: format, options: .init(quality: o.quality))
            let temp = context.workspace.appendingPathComponent(UUID().uuidString)
            try data.write(to: temp)
            let name = "\(url.deletingPathExtension().lastPathComponent) \(o.mode.suffix).\(format.fileExtension)"
            let out = try MediaOutput.withAccess(folder) { try context.commit(temp, to: folder, name: name) }
            results.append(ImageResult(sourceName: url.lastPathComponent, output: out, inputBytes: MediaOutput.fileSize(url),
                                       outputBytes: Int64(data.count), width: image.width, height: image.height, note: note))
        }
        return results
    }

    static func outputFormat(for url: URL, options o: Options) -> ImageFormat {
        if let f = o.format, f.isWritable, f != .pdf, f != .gif { return f }
        if let f = ImageFormat(url: url), f.isWritable, [.jpeg, .png, .heic, .webp, .tiff].contains(f) { return f }
        return .jpeg
    }

    /// Runs one photo through the chosen mode. Returns the image and an optional note for the result list.
    static func process(_ url: URL, options o: Options, progress: (Double) throws -> Void) throws -> (CGImage, String?) {
        switch o.mode {
        case .auto:
            return (try Enhancer.autoEnhance(try ImageIOKit.image(url: url, maxPixel: maxInput), strength: o.strength), nil)
        case .denoise:
            return (try Enhancer.denoise(try ImageIOKit.image(url: url, maxPixel: maxInput), strength: o.strength), nil)
        case .sharpen:
            return (try Enhancer.sharpen(try ImageIOKit.image(url: url, maxPixel: maxInput), strength: o.strength), nil)
        case .restore:
            let input = try ImageIOKit.image(url: url, maxPixel: maxInput)
            var out = try Enhancer.restore(input, strength: o.strength)
            var note: String?
            if o.colorizeRestored && ModelStore.isInstalled(.colorizer) && Enhancer.isGrayscale(input) {
                try progress(0.5)
                out = try Enhancer.colorize(try ImageOps.resize(out, .longestSide(maxColorize)), saturation: o.saturation)
                note = "Colorized"
            }
            return (out, note)
        case .colorize:
            let input = try ImageIOKit.image(url: url, maxPixel: maxColorize)
            try progress(0.1)
            return (try Enhancer.colorize(input, saturation: o.saturation), "DDColor")
        case .upscale:
            let size = ImageIOKit.orientedSize(url: url)
            guard size.width > 0 else { throw JobFailure("\(url.lastPathComponent) can't be opened.") }
            let target = o.upscale.size(for: size)
            guard target.width > size.width || target.height > size.height else {
                throw JobFailure("\(url.lastPathComponent) is already \(Int(size.width)) × \(Int(size.height)), the most this tool makes is 8192 px.")
            }
            if o.useAI && ModelStore.isInstalled(.upscaler) {
                // The model always makes 4×: feed it just enough pixels for the target, then resample to the exact size.
                let needed = Int((max(target.width, target.height) / 4).rounded(.up))
                let input = try ImageIOKit.image(url: url, maxPixel: min(needed, Int(max(size.width, size.height))))
                let big = try Enhancer.aiUpscale(input, progress: progress)
                var exact = big
                if big.width != Int(target.width) || big.height != Int(target.height) {
                    exact = try ImageOps.resize(big, .exact(width: Int(target.width), height: Int(target.height), mode: .stretch), allowUpscale: true)
                }
                return (exact, "Real-ESRGAN")
            }
            let input = try ImageIOKit.image(url: url)
            return (try Enhancer.standardUpscale(input, to: target), "Standard")
        }
    }
}
