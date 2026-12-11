import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Output formats the image tools can write. What is actually offered is checked at runtime
/// (`ImageFormat.writable`), because ImageIO's encoders differ between iOS versions and the simulator.
public enum ImageFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case jpeg, png, heic, webp, avif, tiff, gif, bmp, pdf

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .jpeg: "JPG"
        case .png: "PNG"
        case .heic: "HEIC"
        case .webp: "WebP"
        case .avif: "AVIF"
        case .tiff: "TIFF"
        case .gif: "GIF"
        case .bmp: "BMP"
        case .pdf: "PDF"
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        default: rawValue
        }
    }

    /// The uniform type identifier ImageIO uses for this format.
    public var typeIdentifier: String {
        switch self {
        case .jpeg: UTType.jpeg.identifier
        case .png: UTType.png.identifier
        case .heic: UTType.heic.identifier
        case .webp: UTType.webP.identifier
        case .avif: "public.avif"
        case .tiff: UTType.tiff.identifier
        case .gif: UTType.gif.identifier
        case .bmp: UTType.bmp.identifier
        case .pdf: UTType.pdf.identifier
        }
    }

    /// Has a quality setting (lossy encoder).
    public var isLossy: Bool { [.jpeg, .heic, .webp, .avif].contains(self) }

    /// Keeps an alpha channel.
    public var supportsAlpha: Bool { [.png, .heic, .webp, .avif, .tiff, .gif, .pdf].contains(self) }

    /// Can carry EXIF/GPS metadata.
    public var supportsMetadata: Bool { [.jpeg, .heic, .tiff, .png, .avif, .webp].contains(self) }

    /// True when this device can write the format (ImageIO encoders, plus libwebp and the PDF writer).
    public var isWritable: Bool { Self.writable.contains(self) }

    public static let writable: [ImageFormat] = {
        let types = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        return allCases.filter { f in
            switch f {
            case .webp, .pdf: true                      // libwebp / Core Graphics PDF
            default: types.contains(f.typeIdentifier)
            }
        }
    }()

    /// Detects a format from a file extension or UTI (used for "same as input").
    public init?(url: URL) {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg", "jpe": self = .jpeg
        case "png": self = .png
        case "heic", "heif", "hif": self = .heic
        case "webp": self = .webp
        case "avif": self = .avif
        case "tif", "tiff": self = .tiff
        case "gif": self = .gif
        case "bmp": self = .bmp
        case "pdf": self = .pdf
        default: return nil
        }
    }
}

/// File types the image tools accept (anything ImageIO can decode, plus PDF pages via its first page).
public enum ImageTypes {
    public static let readable: [UTType] = [.image, .heic, .webP, .rawImage, .pdf]

    public static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image)
    }
}
