import Foundation
import CoreGraphics
import CoreText
import NexCore

/// One palette entry: its colour and how much of the picture it covers (0...1).
public struct PaletteColor: Sendable, Hashable, Identifiable {
    public var id: String { rgb.hex }
    public let rgb: RGB
    public let share: Double
}

/// Pixels of an image, sampled for picking and palette extraction.
public struct PixelSample: Sendable {
    public let width: Int
    public let height: Int
    /// RGBA8, straight alpha, sRGB, top row first.
    public let rgba: [UInt8]

    public init(_ image: CGImage, maxSide: Int) {
        let s = min(1, Double(maxSide) / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * s)), h = max(1, Int(Double(image.height) * s))
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { p in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: ImageIOKit.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        width = w; height = h; rgba = buf
    }

    /// Colour at a point given in 0...1 coordinates (top-left origin), averaged over a small square.
    public func color(atUnit p: CGPoint, radius: Int = 1) -> RGB? {
        let cx = Int((p.x * Double(width)).rounded(.down)), cy = Int((p.y * Double(height)).rounded(.down))
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for y in (cy - radius)...(cy + radius) where y >= 0 && y < height {
            for x in (cx - radius)...(cx + radius) where x >= 0 && x < width {
                let i = (y * width + x) * 4
                let a = Double(rgba[i + 3])
                guard a > 0 else { continue }
                r += Double(rgba[i]) / a; g += Double(rgba[i + 1]) / a; b += Double(rgba[i + 2]) / a; n += 1
            }
        }
        guard n > 0 else { return nil }
        return RGB(r: r / n, g: g / n, b: b / n)
    }
}

/// k-means palette extraction in the OKLab colour space (perceptually even), deterministic.
public enum ColorExtractor {
    public static func palette(from image: CGImage, count: Int) -> [PaletteColor] {
        palette(from: PixelSample(image, maxSide: 96), count: count)
    }

    public static func palette(from sample: PixelSample, count: Int) -> [PaletteColor] {
        var points: [SIMD3<Double>] = []
        points.reserveCapacity(sample.width * sample.height)
        var i = 0
        while i < sample.rgba.count {
            let a = Double(sample.rgba[i + 3])
            if a > 127 {
                points.append(OKLab.from(RGB(r: Double(sample.rgba[i]) / a, g: Double(sample.rgba[i + 1]) / a, b: Double(sample.rgba[i + 2]) / a)))
            }
            i += 4
        }
        let k = max(1, min(count, 16))
        guard !points.isEmpty else { return [] }
        // k-means++ seeding with a fixed generator: the same image always gives the same palette.
        var rng: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random() -> Double {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Double(rng >> 11) / Double(1 << 53)
        }
        var centers = [points[points.count / 2]]
        var dist = points.map { d2($0, centers[0]) }
        while centers.count < k {
            let total = dist.reduce(0, +)
            guard total > 0 else { break }
            var target = random() * total
            var chosen = points.count - 1
            for (j, d) in dist.enumerated() { target -= d; if target <= 0 { chosen = j; break } }
            centers.append(points[chosen])
            for j in points.indices { dist[j] = min(dist[j], d2(points[j], points[chosen])) }
        }
        var assignment = [Int](repeating: 0, count: points.count)
        for _ in 0..<20 {
            var changed = false
            for (j, p) in points.enumerated() {
                var best = 0, bestD = Double.infinity
                for (c, center) in centers.enumerated() {
                    let d = d2(p, center)
                    if d < bestD { bestD = d; best = c }
                }
                if assignment[j] != best { assignment[j] = best; changed = true }
            }
            var sums = [SIMD3<Double>](repeating: .zero, count: centers.count)
            var counts = [Int](repeating: 0, count: centers.count)
            for (j, p) in points.enumerated() { sums[assignment[j]] += p; counts[assignment[j]] += 1 }
            for c in centers.indices where counts[c] > 0 { centers[c] = sums[c] / Double(counts[c]) }
            if !changed { break }
        }
        var counts = [Int](repeating: 0, count: centers.count)
        for a in assignment { counts[a] += 1 }
        var result: [PaletteColor] = []
        for (c, center) in centers.enumerated() where counts[c] > 0 {
            result.append(PaletteColor(rgb: OKLab.toRGB(center), share: Double(counts[c]) / Double(points.count)))
        }
        // Merge near-identical colours (flat images) and sort by coverage.
        var merged: [PaletteColor] = []
        for p in result.sorted(by: { $0.share > $1.share }) {
            if let idx = merged.firstIndex(where: { d2(OKLab.from($0.rgb), OKLab.from(p.rgb)) < 0.0004 }) {
                merged[idx] = PaletteColor(rgb: merged[idx].rgb, share: merged[idx].share + p.share)
            } else { merged.append(p) }
        }
        return merged.sorted { $0.share > $1.share }
    }

    static func d2(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let d = a - b
        return (d * d).sum()
    }

    // MARK: Export

    public static func css(_ colors: [RGB]) -> String {
        ":root {\n" + colors.enumerated().map { "  --color-\($0.offset + 1): \($0.element.hex);" }.joined(separator: "\n") + "\n}"
    }

    public static func json(_ colors: [PaletteColor]) -> String {
        let rows = colors.map { c -> String in
            let (r, g, b) = c.rgb.bytes
            return "  {\"hex\": \"\(c.rgb.hex)\", \"rgb\": [\(r), \(g), \(b)], \"share\": \(String(format: "%.3f", c.share))}"
        }
        return "[\n" + rows.joined(separator: ",\n") + "\n]"
    }

    /// A swatch card image (one column per colour with its HEX value).
    public static func swatchCard(_ colors: [RGB], width: Int = 1600) throws -> CGImage {
        guard !colors.isEmpty else { throw JobFailure("No colours.") }
        let height = width / 2
        let col = Double(width) / Double(colors.count)
        return try ImageOps.draw(width: width, height: height) { ctx in
            for (i, c) in colors.enumerated() {
                ctx.setFillColor(c.cgColor)
                ctx.fill(CGRect(x: Double(i) * col, y: 0, width: col + 1, height: Double(height)))
                let size = min(col / 5.5, Double(height) / 10)
                let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
                let textColor = c.prefersDarkText ? CGColor(gray: 0, alpha: 0.85) : CGColor(gray: 1, alpha: 0.95)
                let attrs: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: textColor]
                let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, c.hex as CFString, attrs as CFDictionary))
                let w = CTLineGetTypographicBounds(line, nil, nil, nil)
                ctx.textPosition = CGPoint(x: Double(i) * col + (col - w) / 2, y: size * 1.2)
                CTLineDraw(line, ctx)
            }
        }
    }
}

/// OKLab (Björn Ottosson) conversions from and to sRGB.
enum OKLab {
    static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    static func gamma(_ c: Double) -> Double { c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055 }

    static func from(_ c: RGB) -> SIMD3<Double> {
        let r = linear(c.r), g = linear(c.g), b = linear(c.b)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return SIMD3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                     1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                     0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    static func toRGB(_ v: SIMD3<Double>) -> RGB {
        let l_ = v.x + 0.3963377774 * v.y + 0.2158037573 * v.z
        let m_ = v.x - 0.1055613458 * v.y - 0.0638541728 * v.z
        let s_ = v.x - 0.0894841775 * v.y - 1.2914855480 * v.z
        let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
        func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
        return RGB(r: clamp(gamma(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s)),
                   g: clamp(gamma(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s)),
                   b: clamp(gamma(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)))
    }
}
