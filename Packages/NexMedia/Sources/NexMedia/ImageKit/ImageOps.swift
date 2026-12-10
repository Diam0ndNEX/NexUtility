import Foundation
import CoreGraphics
import NexCore

/// How an image is fitted into an exact width and height.
public enum FitMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case fit, fill, pad, stretch
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .fit: "Fit inside"
        case .fill: "Fill and crop"
        case .pad: "Fit and pad"
        case .stretch: "Stretch"
        }
    }
}

/// The resize step of the converter.
public enum ResizeSpec: Codable, Sendable, Equatable, Hashable {
    case none
    case longestSide(Int)
    case width(Int)
    case height(Int)
    case exact(width: Int, height: Int, mode: FitMode)
    case percent(Double)
    case megapixels(Double)

    /// The canvas size and where the image is drawn on it, for a source of `size`.
    /// Never upscales for longest side / width / height / megapixels unless `allowUpscale`.
    public func layout(for size: CGSize, allowUpscale: Bool = false) -> (canvas: CGSize, drawRect: CGRect) {
        let w = max(size.width, 1), h = max(size.height, 1)
        func scaled(_ s: Double) -> (CGSize, CGRect) {
            let s = allowUpscale ? s : min(s, 1)
            let c = CGSize(width: max(1, (w * s).rounded()), height: max(1, (h * s).rounded()))
            return (c, CGRect(origin: .zero, size: c))
        }
        switch self {
        case .none: return scaled(1)
        case .longestSide(let px): return scaled(Double(max(px, 1)) / max(w, h))
        case .width(let px): return scaled(Double(max(px, 1)) / w)
        case .height(let px): return scaled(Double(max(px, 1)) / h)
        case .percent(let p): return scaled(max(p, 0.1) / 100)
        case .megapixels(let mp): return scaled((max(mp, 0.01) * 1_000_000 / (w * h)).squareRoot())
        case .exact(let tw, let th, let mode):
            let canvas = CGSize(width: max(tw, 1), height: max(th, 1))
            switch mode {
            case .stretch:
                return (canvas, CGRect(origin: .zero, size: canvas))
            case .fill:
                let s = max(canvas.width / w, canvas.height / h)
                let d = CGSize(width: w * s, height: h * s)
                return (canvas, CGRect(x: (canvas.width - d.width) / 2, y: (canvas.height - d.height) / 2, width: d.width, height: d.height))
            case .pad:
                let s = min(canvas.width / w, canvas.height / h)
                let d = CGSize(width: w * s, height: h * s)
                return (canvas, CGRect(x: (canvas.width - d.width) / 2, y: (canvas.height - d.height) / 2, width: d.width, height: d.height))
            case .fit:
                let s = min(canvas.width / w, canvas.height / h)
                let c = CGSize(width: max(1, (w * s).rounded()), height: max(1, (h * s).rounded()))
                return (c, CGRect(origin: .zero, size: c))
            }
        }
    }
}

/// Pixel operations on CGImage (Core Graphics, thread-safe).
public enum ImageOps {
    /// An 8-bit RGBA context in `space` (sRGB by default).
    public static func context(width: Int, height: Int, space: CGColorSpace = ImageIOKit.sRGB, opaque: Bool = false) -> CGContext? {
        let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = CGContext(data: nil, width: max(width, 1), height: max(height, 1), bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: info)
        ctx?.interpolationQuality = .high
        return ctx
    }

    /// A colour space we can draw into (RGB model); grayscale/CMYK sources go to sRGB.
    public static func workingSpace(for image: CGImage) -> CGColorSpace {
        if let s = image.colorSpace, s.model == .rgb, CGColorSpaceSupportsOutput(s) { return s }
        return ImageIOKit.sRGB
    }

    public static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    /// Resizes per `spec`; `background` fills padding (nil = transparent).
    public static func resize(_ image: CGImage, _ spec: ResizeSpec, background: CGColor? = nil,
                              space: CGColorSpace? = nil, allowUpscale: Bool = false) throws -> CGImage {
        let (canvas, rect) = spec.layout(for: CGSize(width: image.width, height: image.height), allowUpscale: allowUpscale)
        if spec == .none || (Int(canvas.width) == image.width && Int(canvas.height) == image.height && rect.origin == .zero
                             && Int(rect.width) == image.width && background == nil && space == nil) {
            return image
        }
        return try draw(width: Int(canvas.width), height: Int(canvas.height), space: space ?? workingSpace(for: image),
                        background: background) { ctx in
            ctx.draw(image, in: rect)
        }
    }

    /// Draws onto a new canvas.
    public static func draw(width: Int, height: Int, space: CGColorSpace = ImageIOKit.sRGB, background: CGColor? = nil,
                            _ body: (CGContext) throws -> Void) throws -> CGImage {
        guard width > 0, height > 0, width <= 65_000, height <= 65_000, width * height <= 400_000_000 else {
            throw JobFailure("The result would be \(width) × \(height) pixels, which is too large.")
        }
        guard let ctx = context(width: width, height: height, space: space) else {
            throw JobFailure("Not enough memory for a \(width) × \(height) image.")
        }
        if let background {
            ctx.setFillColor(background)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        try body(ctx)
        guard let out = ctx.makeImage() else { throw JobFailure("Drawing the image failed.") }
        return out
    }

    /// Removes transparency by drawing over a solid colour (for JPG).
    public static func flatten(_ image: CGImage, background: CGColor) throws -> CGImage {
        guard hasAlpha(image) else { return image }
        return try draw(width: image.width, height: image.height, space: workingSpace(for: image), background: background) {
            $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    /// Converts the pixels into another colour space (sRGB / Display P3).
    public static func convert(_ image: CGImage, to space: CGColorSpace) throws -> CGImage {
        if let s = image.colorSpace, s.name == space.name { return image }
        return try draw(width: image.width, height: image.height, space: space) {
            $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    /// Crops in top-left pixel coordinates (UI coordinates).
    public static func crop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !r.isEmpty else { return nil }
        return image.cropping(to: r)
    }

    public static func cgColor(hex: String, alpha: Double = 1) -> CGColor {
        let rgb = RGB(hex: hex) ?? RGB(r: 1, g: 1, b: 1)
        return CGColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: alpha)
    }
}

/// An sRGB colour with 0...1 components.
public struct RGB: Codable, Sendable, Hashable {
    public var r: Double, g: Double, b: Double
    public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        r = Double((v >> 16) & 0xFF) / 255; g = Double((v >> 8) & 0xFF) / 255; b = Double(v & 0xFF) / 255
    }

    public var hex: String {
        String(format: "#%02X%02X%02X", Self.byte(r), Self.byte(g), Self.byte(b))
    }

    public var bytes: (Int, Int, Int) { (Self.byte(r), Self.byte(g), Self.byte(b)) }

    static func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }

    /// Hue 0...360, saturation and lightness 0...100.
    public var hsl: (h: Double, s: Double, l: Double) {
        let mx = max(r, g, b), mn = min(r, g, b)
        let l = (mx + mn) / 2
        guard mx != mn else { return (0, 0, l * 100) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == r { h = (g - b) / d + (g < b ? 6 : 0) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h *= 60
        return (h, s * 100, l * 100)
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// Text colour that reads well on this colour.
    public var prefersDarkText: Bool { luminance > 0.4 }

    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
}
