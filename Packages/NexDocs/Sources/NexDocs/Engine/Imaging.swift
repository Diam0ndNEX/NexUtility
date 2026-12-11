import Foundation
import PDFKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Image formats the document tools write.
public enum DocImageFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    case jpeg, png, heic
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .heic: "HEIC"
        }
    }
    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .heic: "heic"
        }
    }
    var utType: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        }
    }
}

public enum PageRenderer {
    /// Largest bitmap we render (about 100 megapixels), so a huge page at 600 DPI can't exhaust memory.
    static let maxPixels: Double = 100_000_000

    /// Renders a page upright (its rotation and crop box) on white at `dpi`.
    public static func image(of page: PDFPage, dpi: Double, grayscale: Bool = false) -> CGImage? {
        guard let ref = page.pageRef else { return nil }
        let box = page.bounds(for: .cropBox)
        let size = PageGeometry.displaySize(box: box, rotation: page.rotation)
        guard size.width > 0, size.height > 0 else { return nil }
        var scale = dpi / 72
        let pixels = Double(size.width) * Double(size.height) * scale * scale
        if pixels > maxPixels { scale *= (maxPixels / pixels).squareRoot() }
        let w = max(1, Int((Double(size.width) * scale).rounded()))
        let h = max(1, Int((Double(size.height) * scale).rounded()))
        guard let ctx = bitmap(width: w, height: h, grayscale: grayscale) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        PageGeometry.draw(ref, box: box, rotation: page.rotation, scale: CGFloat(scale), in: ctx)
        return ctx.makeImage()
    }

    static func bitmap(width: Int, height: Int, grayscale: Bool) -> CGContext? {
        if grayscale {
            return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }
}

public enum ImageEncoder {
    /// Encodes `image`; `quality` 0...1 for JPEG and HEIC. `dpi` is stored in the file.
    public static func data(_ image: CGImage, format: DocImageFormat, quality: Double = 0.85, dpi: Double? = nil) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, format.utType.identifier as CFString, 1, nil)
        else { return nil }
        var props: [CFString: Any] = [:]
        if format != .png { props[kCGImageDestinationLossyCompressionQuality] = min(max(quality, 0.05), 1) }
        if let dpi { props[kCGImagePropertyDPIWidth] = dpi; props[kCGImagePropertyDPIHeight] = dpi }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// A JPEG-backed image: Quartz embeds its bytes in a PDF as they are (no re-encode to Flate).
    public static func jpegBacked(_ image: CGImage, quality: Double) -> CGImage? {
        guard let jpeg = data(image, format: .jpeg, quality: quality),
              let provider = CGDataProvider(data: jpeg as CFData) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

public enum ImageLoader {
    /// Decodes an image upright (EXIF orientation applied), scaled so its long side is at most `maxPixel`.
    /// Works for HEIC, JPEG, PNG, WebP, TIFF, GIF (first frame), DNG and other RAW formats ImageIO knows.
    public static func load(_ url: URL, maxPixel: Int = 6000) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return load(src, maxPixel: maxPixel)
    }

    public static func load(data: Data, maxPixel: Int = 6000) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return load(src, maxPixel: maxPixel)
    }

    static func load(_ src: CGImageSource, maxPixel: Int) -> CGImage? {
        guard CGImageSourceGetCount(src) > 0 else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(src)
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, index, opts as CFDictionary)
    }

    /// Upright pixel size without decoding.
    public static func pixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let orientation = p[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// EXIF "date taken", if any.
    public static func dateTaken(_ url: URL) -> Date? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f.date(from: s)
    }

    /// True for files ImageIO can open as images.
    public static func isImage(_ url: URL) -> Bool {
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) { return true }
        return false
    }
}
