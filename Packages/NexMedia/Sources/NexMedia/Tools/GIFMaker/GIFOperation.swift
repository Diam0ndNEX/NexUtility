import Foundation
import AVFoundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import NexCore

public enum AnimationFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case gif, webp, apng, mp4
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .gif: "GIF"
        case .webp: "Animated WebP"
        case .apng: "Animated PNG"
        case .mp4: "MP4 video"
        }
    }
    public var fileExtension: String {
        switch self {
        case .gif: "gif"
        case .webp: "webp"
        case .apng: "png"
        case .mp4: "mp4"
        }
    }
}

public enum CropAspectRatio: String, CaseIterable, Codable, Sendable, Identifiable {
    case original, square, portrait45, landscape169, portrait916
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .original: "Original"
        case .square: "1:1"
        case .portrait45: "4:5"
        case .landscape169: "16:9"
        case .portrait916: "9:16"
        }
    }
    var ratio: Double? {
        switch self {
        case .original: nil
        case .square: 1
        case .portrait45: 4.0 / 5
        case .landscape169: 16.0 / 9
        case .portrait916: 9.0 / 16
        }
    }
}

/// Makes GIF, animated WebP/PNG or MP4 from a video clip or a set of photos, and splits animations into frames.
public struct GIFOperation: ToolOperation {
    public enum Source: Sendable {
        case video(URL)
        case images([URL])
        /// Split an animated image into PNG frames.
        case split(URL)
    }

    public struct Options: Codable, Sendable, Hashable {
        public var format: AnimationFormat = .gif
        public var fps = 12.0
        public var width = 480
        public var loopCount = 0
        public var boomerang = false
        public var reverse = false
        public var speed = 1.0
        public var start = 0.0
        /// 0 = to the end (max 60 s of output).
        public var end = 0.0
        /// Seconds each photo is shown.
        public var photoDuration = 0.6
        public var crop: CropAspectRatio = .original
        public var caption = ""
        public var captionAtTop = false
        public var captionSizePercent = 9.0
        public var captionColor = "#FFFFFF"
        public var captionOutline = true
        public var quality = 0.8
        public init() {}
    }

    public struct Output: Sendable {
        public var result: ImageResult
        public var frameCount: Int
        public var duration: Double
        public var frameURLs: [URL] = []
    }

    public let source: Source
    public let outputFolder: URL?
    public var toolID: String { GIFMakerTool.id }
    static let maxFrames = 600

    public init(source: Source, outputFolder: URL? = nil) { self.source = source; self.outputFolder = outputFolder }

    public func run(options o: Options, context: JobContext) async throws -> Output {
        let folder = outputFolder ?? MediaOutput.folder("GIFs")
        if case .split(let url) = source { return try split(url, folder: folder, context: context) }

        var frames: [CGImage]
        var delays: [Double]
        var inputBytes: Int64 = 0
        switch source {
        case .video(let url):
            inputBytes = MediaOutput.fileSize(url)
            let v = try await Self.videoFrames(url, options: o, context: context)
            frames = v.0
            delays = v.1
        case .images(let urls):
            guard urls.count >= 2 else { throw JobFailure("Choose at least two photos.") }
            inputBytes = urls.reduce(0) { $0 + MediaOutput.fileSize($1) }
            frames = []
            for (i, url) in urls.prefix(Self.maxFrames).enumerated() {
                try context.checkCancellation()
                context.report(Double(i) / Double(urls.count) * 0.5, "Reading \(url.lastPathComponent)")
                frames.append(try ImageIOKit.image(url: url, maxPixel: max(o.width * 2, 64)))
            }
            delays = Array(repeating: max(0.02, o.photoDuration), count: frames.count)
        case .split: fatalError("handled above")
        }
        guard !frames.isEmpty else { throw JobFailure("No frames could be read.") }
        context.report(0.55, "Preparing \(frames.count) frames")
        frames = try Self.prepare(frames, options: o)
        if o.reverse { frames.reverse(); delays.reverse() }
        if o.boomerang && frames.count > 2 {
            frames += frames.dropFirst().dropLast().reversed()
            delays += delays.dropFirst().dropLast().reversed()
        }
        try context.checkCancellation()
        context.report(0.7, "Encoding \(o.format.title)")
        let temp = context.workspace.appendingPathComponent("anim.\(o.format.fileExtension)")
        switch o.format {
        case .gif:
            try ImageIOKit.writeAnimation(frames, delays: delays, loopCount: o.loopCount, to: temp, typeIdentifier: UTType.gif.identifier)
        case .apng:
            try ImageIOKit.writeAnimation(frames, delays: delays, loopCount: o.loopCount, to: temp, typeIdentifier: UTType.png.identifier)
        case .webp:
            try WebPCodec.encodeAnimation(frames, delays: delays, loopCount: o.loopCount, quality: o.quality, lossless: false).write(to: temp)
        case .mp4:
            try await Self.writeMP4(frames, delays: delays, to: temp, context: context)
        }
        let base: String = {
            switch source {
            case .video(let u): return u.deletingPathExtension().lastPathComponent
            case .images(let us): return us.first.map { $0.deletingPathExtension().lastPathComponent } ?? "Animation"
            case .split: return "Animation"
            }
        }()
        let out = try MediaOutput.withAccess(folder) { try context.commit(temp, to: folder, name: "\(base).\(o.format.fileExtension)") }
        let duration = delays.reduce(0, +)
        return Output(result: ImageResult(sourceName: base, output: out, inputBytes: inputBytes, outputBytes: MediaOutput.fileSize(out),
                                          width: frames[0].width, height: frames[0].height,
                                          note: "\(frames.count) frames · \(String(format: "%.1f", duration)) s"),
                      frameCount: frames.count, duration: duration)
    }

    /// Frames at `fps` between start and end, honouring speed (a 2× GIF samples twice as much video per frame).
    static func videoFrames(_ url: URL, options o: Options, context: JobContext) async throws -> ([CGImage], [Double]) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw JobFailure("This video can't be read.") }
        let start = min(max(0, o.start), duration)
        let end = o.end > start ? min(o.end, duration) : duration
        let fps = min(max(o.fps, 1), 50)
        let speed = min(max(o.speed, 0.1), 8)
        let step = speed / fps                       // seconds of video per output frame
        let count = min(Int(((end - start) / step).rounded(.down)) + 1, maxFrames)
        guard count > 0 else { throw JobFailure("The selected range is empty.") }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: o.width * 2, height: o.width * 2)
        let tolerance = CMTime(seconds: step / 2, preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = tolerance
        gen.requestedTimeToleranceAfter = tolerance
        let times = (0..<count).map { CMTime(seconds: start + Double($0) * step, preferredTimescale: 600) }
        var frames: [CGImage] = []
        for await result in gen.images(for: times) {
            try context.checkCancellation()
            if let image = try? result.image { frames.append(image) }
            context.report(Double(frames.count) / Double(count) * 0.5, "Frame \(frames.count) of \(count)")
        }
        return (frames, Array(repeating: 1 / fps, count: frames.count))
    }

    /// Crop, scale to the output width (even sizes for MP4) and draw the caption.
    static func prepare(_ frames: [CGImage], options o: Options) throws -> [CGImage] {
        guard let first = frames.first else { return [] }
        let srcW = Double(first.width), srcH = Double(first.height)
        var crop = CGRect(x: 0, y: 0, width: srcW, height: srcH)
        if let r = o.crop.ratio {
            if srcW / srcH > r { let w = srcH * r; crop = CGRect(x: (srcW - w) / 2, y: 0, width: w, height: srcH) }
            else { let h = srcW / r; crop = CGRect(x: 0, y: (srcH - h) / 2, width: srcW, height: h) }
        }
        var outW = Double(min(max(o.width, 32), 2048))
        outW = min(outW, crop.width)
        var outH = (outW * crop.height / crop.width).rounded()
        if o.format == .mp4 { outW = (outW / 2).rounded(.down) * 2; outH = (outH / 2).rounded(.down) * 2 }
        let W = Int(outW), H = Int(outH)
        let line = captionLine(o, width: Double(W))
        return try frames.map { frame in
            try autoreleasepool {
                try ImageOps.draw(width: W, height: H, background: CGColor(gray: 0, alpha: 1)) { ctx in
                    // Photos may differ in size: fill the frame, centred.
                    let fw = Double(frame.width), fh = Double(frame.height)
                    var c = CGRect(x: 0, y: 0, width: fw, height: fh)
                    let r = outW / outH
                    if fw / fh > r { let w = fh * r; c = CGRect(x: (fw - w) / 2, y: 0, width: w, height: fh) }
                    else { let h = fw / r; c = CGRect(x: 0, y: (fh - h) / 2, width: fw, height: h) }
                    if let cropped = frame.cropping(to: c.integral) {
                        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: W, height: H))
                    }
                    if let caption = line {
                        let (l, size) = caption
                        let x = (Double(W) - size.width) / 2
                        let margin = Double(H) * 0.05
                        let y = o.captionAtTop ? Double(H) - margin - size.height : margin
                        ctx.textPosition = CGPoint(x: x, y: y + size.height * 0.22)
                        CTLineDraw(l, ctx)
                    }
                }
            }
        }
    }

    static func captionLine(_ o: Options, width: Double) -> (CTLine, CGSize)? {
        let text = o.caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var size = width * o.captionSizePercent / 100
        var line: CTLine
        var w: Double
        repeat {
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
            let rgb = RGB(hex: o.captionColor) ?? RGB(r: 1, g: 1, b: 1)
            var attrs: [CFString: Any] = [kCTFontAttributeName: font,
                                          kCTForegroundColorAttributeName: CGColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)]
            if o.captionOutline {
                attrs[kCTStrokeWidthAttributeName] = -6.0   // negative: fill and stroke
                attrs[kCTStrokeColorAttributeName] = rgb.prefersDarkText ? CGColor(gray: 0, alpha: 1) : CGColor(gray: 0, alpha: 0.9)
            }
            line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary))
            w = CTLineGetTypographicBounds(line, nil, nil, nil)
            size *= 0.9
        } while w > width * 0.94 && size > 6
        return (line, CGSize(width: w, height: size / 0.9))
    }

    /// H.264 MP4 through AVAssetWriter.
    static func writeMP4(_ frames: [CGImage], delays: [Double], to url: URL, context: JobContext) async throws {
        guard let first = frames.first else { return }
        let w = first.width, h = first.height
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(400_000, w * h * 4)],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h, kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw JobFailure(writer.error?.localizedDescription ?? "Video writer failed.") }
        writer.startSession(atSourceTime: .zero)
        var time = 0.0
        for (i, frame) in frames.enumerated() {
            try context.checkCancellation()
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            guard let pool = adaptor.pixelBufferPool else { throw JobFailure("Video writer failed.") }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let buffer = pb else { throw JobFailure("Out of memory while writing video.") }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: ImageIOKit.sRGB,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(seconds: time, preferredTimescale: 600))
            time += delays[min(i, delays.count - 1)]
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: time, preferredTimescale: 600))
        await writer.finishWriting()
        if writer.status != .completed { throw JobFailure(writer.error?.localizedDescription ?? "Video writer failed.") }
    }

    /// Splits an animated GIF/PNG/WebP into numbered PNG frames.
    func split(_ url: URL, folder: URL, context: JobContext) throws -> Output {
        let src = try SecurityScoped.access(url) { try ImageIOKit.source(url) }
        let count = CGImageSourceGetCount(src)
        guard count > 1 else { throw JobFailure("\(url.lastPathComponent) has only one frame.") }
        let base = url.deletingPathExtension().lastPathComponent
        let sub = folder.appendingPathComponent("\(base) frames", isDirectory: true)
        var urls: [URL] = []
        var total = 0.0
        var size = (0, 0)
        for i in 0..<count {
            try context.checkCancellation()
            context.report(Double(i) / Double(count), "Frame \(i + 1) of \(count)")
            let frame = try ImageIOKit.image(src, index: i)
            size = (frame.width, frame.height)
            total += ImageIOKit.frameDelay(src, index: i)
            let temp = context.workspace.appendingPathComponent(UUID().uuidString)
            try ImageIOKit.encode(frame, as: .png).write(to: temp)
            urls.append(try MediaOutput.withAccess(folder) {
                try context.commit(temp, to: sub, name: String(format: "%@ %04d.png", base, i + 1), replace: true)
            })
        }
        let bytes = urls.reduce(Int64(0)) { $0 + MediaOutput.fileSize($1) }
        return Output(result: ImageResult(sourceName: url.lastPathComponent, output: urls[0], inputBytes: MediaOutput.fileSize(url),
                                          outputBytes: bytes, width: size.0, height: size.1,
                                          note: "\(count) frames saved to the folder “\(base) frames”."),
                      frameCount: count, duration: total, frameURLs: urls)
    }
}
