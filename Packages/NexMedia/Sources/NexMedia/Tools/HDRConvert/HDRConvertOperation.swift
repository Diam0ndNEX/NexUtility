import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import NexCore

/// HDR photos to SDR (tone mapped) and SDR photos to HDR (with a gain map, so they still look right on SDR screens).
public struct HDRConvertOperation: ToolOperation {
    public enum Direction: String, CaseIterable, Codable, Sendable, Identifiable {
        case toSDR, toHDR
        public var id: String { rawValue }
        public var title: String { self == .toSDR ? "HDR to SDR" : "SDR to HDR" }
    }

    public enum HDROutput: String, CaseIterable, Codable, Sendable, Identifiable {
        case gainMapHEIC, gainMapJPEG, pq10HEIC
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .gainMapHEIC: "HEIC with gain map"
            case .gainMapJPEG: "JPG with gain map"
            case .pq10HEIC: "10-bit HEIC (PQ)"
            }
        }
        var ext: String { self == .gainMapJPEG ? "jpg" : "heic" }
    }

    public struct Options: Codable, Sendable, Hashable {
        public var direction: Direction = .toSDR
        public var sdrFormat: ImageFormat = .jpeg
        public var hdrOutput: HDROutput = .gainMapHEIC
        /// How much brighter than SDR white the highlights may get (2 = one stop).
        public var headroom = 2.5
        /// Where highlights start to be boosted (0...1 of the SDR range).
        public var threshold = 0.6
        public var quality = 0.9
        public var keepMetadata = true
        public init() {}
    }

    public let urls: [URL]
    public let outputFolder: URL?
    public var toolID: String { HDRConvertTool.id }
    public init(urls: [URL], outputFolder: URL? = nil) { self.urls = urls; self.outputFolder = outputFolder }

    public func run(options o: Options, context: JobContext) async throws -> [ImageResult] {
        guard !urls.isEmpty else { throw JobFailure("Choose at least one photo.") }
        let folder = outputFolder ?? MediaOutput.folder(o.direction == .toSDR ? "SDR" : "HDR")
        var results: [ImageResult] = []
        for (i, url) in urls.enumerated() {
            try context.checkCancellation()
            context.report(Double(i) / Double(urls.count), url.lastPathComponent)
            let (data, ext, size, note) = try SecurityScoped.access(url) { try Self.convert(url, options: o) }
            let temp = context.workspace.appendingPathComponent(UUID().uuidString)
            try data.write(to: temp)
            let base = url.deletingPathExtension().lastPathComponent
            let out = try MediaOutput.withAccess(folder) {
                try context.commit(temp, to: folder, name: "\(base) \(o.direction == .toSDR ? "SDR" : "HDR").\(ext)")
            }
            results.append(ImageResult(sourceName: url.lastPathComponent, output: out, inputBytes: MediaOutput.fileSize(url),
                                       outputBytes: Int64(data.count), width: Int(size.width), height: Int(size.height), note: note))
        }
        return results
    }

    /// How much HDR headroom a file has (1 = SDR).
    public static func headroom(of url: URL) -> Double {
        guard let image = CIImage(contentsOf: url, options: [.expandToHDR: true]) else { return 1 }
        return max(1, Double(image.contentHeadroom))
    }

    static func convert(_ url: URL, options o: Options) throws -> (Data, String, CGSize, String?) {
        let ctx = CIKit.context
        switch o.direction {
        case .toSDR:
            guard let hdr = CIImage(contentsOf: url, options: [.expandToHDR: true, .applyOrientationProperty: true]) else {
                throw JobFailure("\(url.lastPathComponent) can't be opened.")
            }
            let head = Double(hdr.contentHeadroom)
            let mapped: CIImage
            if head > 1.01 {
                let f = CIFilter.toneMapHeadroom()
                f.inputImage = hdr
                f.sourceHeadroom = Float(head)
                f.targetHeadroom = 1
                mapped = f.outputImage ?? hdr
            } else {
                mapped = hdr
            }
            let space = ImageIOKit.displayP3
            let format = o.sdrFormat
            let extent = mapped.extent
            let data: Data?
            switch format {
            case .heic: data = ctx.heifRepresentation(of: mapped, format: .RGBA8, colorSpace: space,
                                                      options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): o.quality])
            case .png: data = ctx.pngRepresentation(of: mapped, format: .RGBA8, colorSpace: space)
            default: data = ctx.jpegRepresentation(of: mapped, colorSpace: space,
                                                   options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): o.quality])
            }
            guard let data else { throw JobFailure("Writing the SDR image failed.") }
            let ext = format == .heic ? "heic" : format == .png ? "png" : "jpg"
            return (data, ext, extent.size, head > 1.01 ? String(format: "Tone mapped from %.1f× headroom.", head) : "This photo was already SDR; converted without changes.")
        case .toHDR:
            guard let sdr = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
                throw JobFailure("\(url.lastPathComponent) can't be opened.")
            }
            let hdr = expand(sdr, headroom: o.headroom, threshold: o.threshold)
            let p3 = ImageIOKit.displayP3
            let q = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
            let data: Data?
            switch o.hdrOutput {
            case .gainMapHEIC:
                data = ctx.heifRepresentation(of: sdr, format: .RGBA8, colorSpace: p3, options: [.hdrImage: hdr, q: o.quality])
            case .gainMapJPEG:
                data = ctx.jpegRepresentation(of: sdr, colorSpace: p3, options: [.hdrImage: hdr, q: o.quality])
            case .pq10HEIC:
                guard let pq = CGColorSpace(name: CGColorSpace.displayP3_PQ) else { throw JobFailure("PQ colour space unavailable.") }
                data = try ctx.heif10Representation(of: hdr, colorSpace: pq, options: [q: o.quality])
            }
            guard let data else { throw JobFailure("This device can't write HDR images in this format.") }
            return (data, o.hdrOutput.ext, sdr.extent.size, String(format: "Highlights boosted up to %.1f× SDR white.", o.headroom))
        }
    }

    /// Inverse tone mapping: keeps midtones, lifts bright areas above SDR white.
    public static func expand(_ sdr: CIImage, headroom: Double, threshold: Double) -> CIImage {
        // Core Image works in linear light, so exposure here scales real brightness.
        // The mask is built on gamma-encoded grey so the threshold matches what you see.
        let gray = sdr.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            .applyingFilter("CILinearToSRGBToneCurve")
        let t = min(max(threshold, 0.05), 0.95)
        let curve = CIFilter.toneCurve()
        curve.inputImage = gray
        curve.point0 = CGPoint(x: 0, y: 0)
        curve.point1 = CGPoint(x: t, y: 0)
        curve.point2 = CGPoint(x: t + (1 - t) * 0.5, y: 0.35)
        curve.point3 = CGPoint(x: t + (1 - t) * 0.85, y: 0.85)
        curve.point4 = CGPoint(x: 1, y: 1)
        let mask = curve.outputImage ?? gray
        let boosted = sdr.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: log2(max(headroom, 1.01))])
        let blend = CIFilter.blendWithMask()
        blend.inputImage = boosted
        blend.backgroundImage = sdr
        blend.maskImage = mask
        return (blend.outputImage ?? sdr).cropped(to: sdr.extent)
    }
}
