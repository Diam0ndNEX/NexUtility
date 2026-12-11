import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import NexCore

/// Reading and writing images with ImageIO. Everything here is thread-safe and UI-free.
public enum ImageIOKit {
    public static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    public static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!

    public static func source(_ url: URL) throws -> CGImageSource {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0 else {
            throw JobFailure("\(url.lastPathComponent) is not an image this device can open.")
        }
        return src
    }

    public static func source(_ data: Data) throws -> CGImageSource {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else {
            throw JobFailure("This data is not an image this device can open.")
        }
        return src
    }

    /// Properties of the first frame (EXIF, TIFF, GPS... dictionaries).
    public static func properties(_ src: CGImageSource, index: Int = 0) -> [String: Any] {
        (CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [String: Any]) ?? [:]
    }

    public static func properties(url: URL) -> [String: Any] {
        guard let src = try? source(url) else { return [:] }
        return properties(src)
    }

    /// Pixel size after applying the EXIF orientation.
    public static func orientedSize(_ src: CGImageSource, index: Int = 0) -> CGSize {
        let p = properties(src, index: index)
        let w = (p[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue ?? 0
        let h = (p[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue ?? 0
        let o = (p[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        return o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    public static func orientedSize(url: URL) -> CGSize {
        guard let src = try? source(url) else { return .zero }
        return orientedSize(src)
    }

    /// Decodes a frame with the EXIF orientation applied. `maxPixel` downsamples while decoding
    /// (no full-size bitmap in memory), nil keeps the full resolution.
    public static func image(_ src: CGImageSource, index: Int = 0, maxPixel: Int? = nil) throws -> CGImage {
        let full = orientedSize(src, index: index)
        let longest = Int(max(full.width, full.height).rounded())
        let limit = min(maxPixel ?? longest, longest)
        if limit > 0 {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, index, opts as CFDictionary) { return cg }
        }
        // PDFs and a few formats report no size: plain decode.
        guard let cg = CGImageSourceCreateImageAtIndex(src, index, nil) else {
            throw JobFailure("The image could not be decoded.")
        }
        return cg
    }

    public static func image(url: URL, maxPixel: Int? = nil) throws -> CGImage {
        try SecurityScoped.access(url) { try image(try source(url), maxPixel: maxPixel) }
    }

    /// Number of frames (animated GIF/PNG/WebP/HEICS).
    public static func frameCount(url: URL) -> Int {
        guard let src = try? source(url) else { return 0 }
        return CGImageSourceGetCount(src)
    }

    /// Frame delays in seconds for animated images (GIF, APNG, WebP, HEICS).
    public static func frameDelay(_ src: CGImageSource, index: Int) -> Double {
        let p = properties(src, index: index)
        let dicts: [(String, String, String)] = [
            (kCGImagePropertyGIFDictionary as String, kCGImagePropertyGIFUnclampedDelayTime as String, kCGImagePropertyGIFDelayTime as String),
            (kCGImagePropertyPNGDictionary as String, kCGImagePropertyAPNGUnclampedDelayTime as String, kCGImagePropertyAPNGDelayTime as String),
            (kCGImagePropertyWebPDictionary as String, kCGImagePropertyWebPUnclampedDelayTime as String, kCGImagePropertyWebPDelayTime as String),
            (kCGImagePropertyHEICSDictionary as String, kCGImagePropertyHEICSUnclampedDelayTime as String, kCGImagePropertyHEICSDelayTime as String),
        ]
        for (dict, unclamped, clamped) in dicts {
            if let d = p[dict] as? [String: Any] {
                let v = (d[unclamped] as? NSNumber)?.doubleValue ?? (d[clamped] as? NSNumber)?.doubleValue ?? 0
                if v > 0 { return v }
            }
        }
        return 0.1
    }

    // MARK: Encoding

    public struct EncodeOptions: Sendable {
        public var quality: Double = 0.85
        public var lossless = false
        public var progressive = false
        /// Extra properties written with the image (EXIF, GPS...). Orientation is always 1 (pixels are upright).
        public var metadata: [String: Any] = [:]
        /// Pixels per inch stored in the file (PDF page size uses it too).
        public var dpi: Double = 72
        public init(quality: Double = 0.85, lossless: Bool = false, progressive: Bool = false,
                    metadata: [String: Any] = [:], dpi: Double = 72) {
            self.quality = quality; self.lossless = lossless; self.progressive = progressive
            self.metadata = metadata; self.dpi = dpi
        }
    }

    /// Encodes one image into a file format.
    public static func encode(_ image: CGImage, as format: ImageFormat, options: EncodeOptions = EncodeOptions()) throws -> Data {
        switch format {
        case .webp:
            return try WebPCodec.encode(image, quality: options.quality, lossless: options.lossless)
        case .pdf:
            return try pdfData([image], dpi: options.dpi)
        default:
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, format.typeIdentifier as CFString, 1, nil) else {
                throw JobFailure("This device can't write \(format.title).")
            }
            var props = options.metadata
            props[kCGImagePropertyOrientation as String] = 1
            if format.isLossy {
                props[kCGImageDestinationLossyCompressionQuality as String] = options.lossless ? 1.0 : options.quality
            }
            if options.dpi != 72 {
                props[kCGImagePropertyDPIWidth as String] = options.dpi
                props[kCGImagePropertyDPIHeight as String] = options.dpi
            }
            if format == .jpeg, options.progressive {
                var jfif = props[kCGImagePropertyJFIFDictionary as String] as? [String: Any] ?? [:]
                jfif[kCGImagePropertyJFIFIsProgressive as String] = true
                props[kCGImagePropertyJFIFDictionary as String] = jfif
            }
            // A TIFF/EXIF orientation inside the copied dictionaries would rotate the upright pixels again.
            if var tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                tiff[kCGImagePropertyTIFFOrientation as String] = 1
                props[kCGImagePropertyTIFFDictionary as String] = tiff
            }
            props.removeValue(forKey: kCGImagePropertyPixelWidth as String)
            props.removeValue(forKey: kCGImagePropertyPixelHeight as String)
            CGImageDestinationAddImage(dest, image, props as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw JobFailure("Writing \(format.title) failed.") }
            return data as Data
        }
    }

    /// One PDF page per image, page size = pixel size at `dpi`.
    public static func pdfData(_ images: [CGImage], dpi: Double = 72) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { throw JobFailure("PDF writer unavailable.") }
        var box = CGRect.zero
        guard let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw JobFailure("PDF writer unavailable.") }
        for image in images {
            var page = CGRect(x: 0, y: 0, width: Double(image.width) * 72 / dpi, height: Double(image.height) * 72 / dpi)
            let info = [kCGPDFContextMediaBox as String: NSData(bytes: &page, length: MemoryLayout<CGRect>.size)]
            ctx.beginPDFPage(info as CFDictionary)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: page)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    /// Writes an animation (GIF, APNG, HEICS) with ImageIO.
    public static func writeAnimation(_ frames: [CGImage], delays: [Double], loopCount: Int, to url: URL,
                                      typeIdentifier: String) throws {
        guard !frames.isEmpty else { throw JobFailure("No frames to write.") }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, typeIdentifier as CFString, frames.count, nil) else {
            throw JobFailure("This device can't write this animation format.")
        }
        let fileProps: [String: Any]
        let frameKey: (Double) -> [String: Any]
        switch typeIdentifier {
        case UTType.png.identifier:
            fileProps = [kCGImagePropertyPNGDictionary as String: [kCGImagePropertyAPNGLoopCount as String: loopCount]]
            frameKey = { [kCGImagePropertyPNGDictionary as String: [kCGImagePropertyAPNGDelayTime as String: $0,
                                                                     kCGImagePropertyAPNGUnclampedDelayTime as String: $0]] }
        case UTType.heics.identifier:
            fileProps = [kCGImagePropertyHEICSDictionary as String: [kCGImagePropertyHEICSLoopCount as String: loopCount]]
            frameKey = { [kCGImagePropertyHEICSDictionary as String: [kCGImagePropertyHEICSDelayTime as String: $0,
                                                                       kCGImagePropertyHEICSUnclampedDelayTime as String: $0]] }
        default:
            fileProps = [kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFLoopCount as String: loopCount,
                                                                    kCGImagePropertyGIFHasGlobalColorMap as String: false]]
            frameKey = { [kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFDelayTime as String: $0,
                                                                     kCGImagePropertyGIFUnclampedDelayTime as String: $0]] }
        }
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)
        for (i, frame) in frames.enumerated() {
            let delay = i < delays.count ? delays[i] : (delays.last ?? 0.1)
            CGImageDestinationAddImage(dest, frame, frameKey(delay) as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else { throw JobFailure("Writing the animation failed.") }
    }
}
