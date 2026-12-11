import Foundation

/// An sRGB color with components 0…1 (values outside 0…1 can appear after conversions from wider gamuts).
public struct RGBColor: Codable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double = 1

    public init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }

    public var clamped: RGBColor { RGBColor(r: c(r), g: c(g), b: c(b), a: c(a)) }
    private func c(_ v: Double) -> Double { min(max(v, 0), 1) }
    public var isInGamut: Bool { [r, g, b].allSatisfy { $0 >= -0.0005 && $0 <= 1.0005 } }

    // MARK: Hex

    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces).lowercased()
        if s.hasPrefix("#") { s.removeFirst() } else if s.hasPrefix("0x") { s.removeFirst(2) }
        guard s.allSatisfy(\.isHexDigit) else { return nil }
        if s.count == 3 || s.count == 4 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        if s.count == 8 {
            self.init(r: Double((v >> 24) & 0xFF) / 255, g: Double((v >> 16) & 0xFF) / 255, b: Double((v >> 8) & 0xFF) / 255, a: Double(v & 0xFF) / 255)
        } else {
            self.init(r: Double((v >> 16) & 0xFF) / 255, g: Double((v >> 8) & 0xFF) / 255, b: Double(v & 0xFF) / 255)
        }
    }

    public var rgb255: (Int, Int, Int) {
        let k = clamped
        return (Int((k.r * 255).rounded()), Int((k.g * 255).rounded()), Int((k.b * 255).rounded()))
    }

    public var hex: String {
        let (r, g, b) = rgb255
        let base = String(format: "#%02X%02X%02X", r, g, b)
        return a < 0.999 ? base + String(format: "%02X", Int((clamped.a * 255).rounded())) : base
    }

    // MARK: HSL / HSB / CMYK

    public var hsl: (h: Double, s: Double, l: Double) {
        let k = clamped
        let mx = max(k.r, k.g, k.b), mn = min(k.r, k.g, k.b)
        let l = (mx + mn) / 2
        guard mx != mn else { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        return (hue(k, mx, d), s, l)
    }

    public var hsb: (h: Double, s: Double, b: Double) {
        let k = clamped
        let mx = max(k.r, k.g, k.b), mn = min(k.r, k.g, k.b)
        let d = mx - mn
        return (d == 0 ? 0 : hue(k, mx, d), mx == 0 ? 0 : d / mx, mx)
    }

    private func hue(_ k: RGBColor, _ mx: Double, _ d: Double) -> Double {
        var h: Double
        if mx == k.r { h = (k.g - k.b) / d + (k.g < k.b ? 6 : 0) }
        else if mx == k.g { h = (k.b - k.r) / d + 2 }
        else { h = (k.r - k.g) / d + 4 }
        h *= 60
        return h >= 360 ? h - 360 : h
    }

    public init(h: Double, s: Double, l: Double, a: Double = 1) {
        func f(_ n: Double) -> Double {
            let k = (n + h / 30).truncatingRemainder(dividingBy: 12)
            let aa = s * min(l, 1 - l)
            return l - aa * max(-1, min(k - 3, 9 - k, 1))
        }
        self.init(r: f(0), g: f(8), b: f(4), a: a)
    }

    public init(h: Double, s: Double, v: Double, a: Double = 1) {
        func f(_ n: Double) -> Double {
            let k = (n + h / 60).truncatingRemainder(dividingBy: 6)
            return v - v * s * max(0, min(k, 4 - k, 1))
        }
        self.init(r: f(5), g: f(3), b: f(1), a: a)
    }

    public var cmyk: (c: Double, m: Double, y: Double, k: Double) {
        let x = clamped
        let k = 1 - max(x.r, x.g, x.b)
        guard k < 1 else { return (0, 0, 0, 1) }
        return ((1 - x.r - k) / (1 - k), (1 - x.g - k) / (1 - k), (1 - x.b - k) / (1 - k), k)
    }

    public init(c: Double, m: Double, y: Double, k: Double) {
        self.init(r: (1 - c) * (1 - k), g: (1 - m) * (1 - k), b: (1 - y) * (1 - k))
    }

    // MARK: Linear light, XYZ, Lab, OKLab, P3

    static func toLinear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func fromLinear(_ v: Double) -> Double {
        let s = v < 0 ? -1.0 : 1.0, a = abs(v)
        return s * (a <= 0.0031308 ? a * 12.92 : 1.055 * pow(a, 1 / 2.4) - 0.055)
    }

    public var linear: (Double, Double, Double) { (Self.toLinear(r), Self.toLinear(g), Self.toLinear(b)) }

    public init(linear l: (Double, Double, Double), a: Double = 1) {
        self.init(r: Self.fromLinear(l.0), g: Self.fromLinear(l.1), b: Self.fromLinear(l.2), a: a)
    }

    /// CIE XYZ (D65).
    public var xyz: (x: Double, y: Double, z: Double) {
        let (r, g, b) = linear
        return (0.4124564 * r + 0.3575761 * g + 0.1804375 * b,
                0.2126729 * r + 0.7151522 * g + 0.0721750 * b,
                0.0193339 * r + 0.1191920 * g + 0.9503041 * b)
    }

    /// CIELAB with the D65 white point.
    public var lab: (l: Double, a: Double, b: Double) {
        let (x, y, z) = xyz
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        let fx = f(x / 0.95047), fy = f(y / 1.0), fz = f(z / 1.08883)
        return (116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    public init(lab: (l: Double, a: Double, b: Double)) {
        let fy = (lab.l + 16) / 116, fx = fy + lab.a / 500, fz = fy - lab.b / 200
        func inv(_ t: Double) -> Double { let t3 = t * t * t; return t3 > 216.0 / 24389 ? t3 : (116 * t - 16) / (24389.0 / 27) }
        let x = inv(fx) * 0.95047, y = inv(fy), z = inv(fz) * 1.08883
        let r = 3.2404542 * x - 1.5371385 * y - 0.4985314 * z
        let g = -0.9692660 * x + 1.8760108 * y + 0.0415560 * z
        let b = 0.0556434 * x - 0.2040259 * y + 1.0572252 * z
        self.init(linear: (r, g, b))
    }

    /// OKLab (Björn Ottosson).
    public var oklab: (l: Double, a: Double, b: Double) {
        let (r, g, b) = linear
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    public var oklch: (l: Double, c: Double, h: Double) {
        let o = oklab
        var h = atan2(o.b, o.a) * 180 / .pi
        if h < 0 { h += 360 }
        return (o.l, sqrt(o.a * o.a + o.b * o.b), h)
    }

    public init(oklch: (l: Double, c: Double, h: Double), a alpha: Double = 1) {
        let a = oklch.c * cos(oklch.h * .pi / 180), b = oklch.c * sin(oklch.h * .pi / 180)
        let l_ = oklch.l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = oklch.l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = oklch.l - 0.0894841775 * a - 1.2914855480 * b
        let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
        self.init(linear: (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                           -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                           -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), a: alpha)
    }

    /// Display P3 components (same transfer curve as sRGB).
    public var displayP3: (r: Double, g: Double, b: Double) {
        let (r, g, b) = linear
        let pr = 0.8224621 * r + 0.1775380 * g + 0.0000000 * b
        let pg = 0.0331941 * r + 0.9668058 * g + 0.0000000 * b
        let pb = 0.0170827 * r + 0.0723974 * g + 0.9105199 * b
        return (Self.fromLinear(pr), Self.fromLinear(pg), Self.fromLinear(pb))
    }

    // MARK: Contrast (WCAG 2)

    public var luminance: Double {
        let k = clamped
        let (r, g, b) = (Self.toLinear(k.r), Self.toLinear(k.g), Self.toLinear(k.b))
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    public static func contrast(_ a: RGBColor, _ b: RGBColor) -> Double {
        let l1 = a.luminance, l2 = b.luminance
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    // MARK: Mixing

    public func mixed(with other: RGBColor, _ t: Double) -> RGBColor {
        RGBColor(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t, a: a + (other.a - a) * t)
    }

    public func rotated(_ degrees: Double) -> RGBColor {
        let h = hsl
        var nh = (h.h + degrees).truncatingRemainder(dividingBy: 360)
        if nh < 0 { nh += 360 }
        return RGBColor(h: nh, s: h.s, l: h.l, a: a)
    }

    /// Distance in OKLab (perceptual), for nearest-name lookup.
    public func distance(to o: RGBColor) -> Double {
        let p = oklab, q = o.oklab
        return sqrt(pow(p.l - q.l, 2) + pow(p.a - q.a, 2) + pow(p.b - q.b, 2))
    }
}

// MARK: - Formats

public enum ColorFormatter {
    static func f(_ v: Double, _ d: Int = 0) -> String {
        let s = String(format: "%.\(d)f", v)
        return s == "-0" ? "0" : s
    }

    public static func all(_ c: RGBColor) -> [(String, String)] {
        let (r, g, b) = c.rgb255
        let hsl = c.hsl, hsb = c.hsb, cmyk = c.cmyk, lab = c.lab, ok = c.oklch, p3 = c.displayP3
        let alpha = c.a < 0.999 ? f(c.a, 2) : nil
        var out: [(String, String)] = [
            ("HEX", c.hex),
            ("RGB", alpha == nil ? "rgb(\(r), \(g), \(b))" : "rgba(\(r), \(g), \(b), \(alpha!))"),
            ("HSL", "hsl(\(f(hsl.h)), \(f(hsl.s * 100))%, \(f(hsl.l * 100))%)"),
            ("HSB / HSV", "\(f(hsb.h))°, \(f(hsb.s * 100))%, \(f(hsb.b * 100))%"),
            ("CMYK", "\(f(cmyk.c * 100))%, \(f(cmyk.m * 100))%, \(f(cmyk.y * 100))%, \(f(cmyk.k * 100))%"),
            ("Lab (D65)", "lab(\(f(lab.l, 1))% \(f(lab.a, 1)) \(f(lab.b, 1)))"),
            ("OKLCH", "oklch(\(f(ok.l * 100, 1))% \(f(ok.c, 3)) \(f(ok.h, 1)))"),
            ("Display P3", "color(display-p3 \(f(p3.r, 4)) \(f(p3.g, 4)) \(f(p3.b, 4)))"),
            ("SwiftUI", "Color(red: \(f(c.r, 3)), green: \(f(c.g, 3)), blue: \(f(c.b, 3))\(alpha.map { ", opacity: \($0)" } ?? ""))"),
            ("UIKit", "UIColor(red: \(f(c.r, 3)), green: \(f(c.g, 3)), blue: \(f(c.b, 3)), alpha: \(f(c.a, 2)))"),
            ("Android", String(format: "0x%02X%02X%02X%02X", Int((c.clamped.a * 255).rounded()), r, g, b)),
        ]
        if let name = NamedColors.exact(c) { out.insert(("CSS name", name), at: 1) }
        return out
    }

    /// Reads any common notation: #hex, rgb(), rgba(), hsl(), hsla(), oklch(), CSS names, "r, g, b" or "r g b".
    public static func parse(_ raw: String) -> RGBColor? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: ";", with: "")
        guard !s.isEmpty else { return nil }
        if let c = RGBColor(hex: s) { return c }
        if let c = NamedColors.color(named: s) { return c }
        let numbers = s.replacingOccurrences(of: "[^0-9.,%/ -]", with: " ", options: .regularExpression)
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).map(String.init).filter { !$0.isEmpty }
        func num(_ t: String, scale: Double) -> Double? {
            if t.hasSuffix("%") { return Double(t.dropLast()).map { $0 / 100 } }
            return Double(t).map { $0 / scale }
        }
        if s.hasPrefix("hsl") || s.hasPrefix("hsb") || s.hasPrefix("hsv") {
            guard numbers.count >= 3, let h = Double(numbers[0].replacingOccurrences(of: "%", with: "")),
                  let x = num(numbers[1], scale: 100), let y = num(numbers[2], scale: 100) else { return nil }
            let a = numbers.count > 3 ? (num(numbers[3], scale: 1) ?? 1) : 1
            return s.hasPrefix("hsl") ? RGBColor(h: h, s: x, l: y, a: a) : RGBColor(h: h, s: x, v: y, a: a)
        }
        if s.hasPrefix("oklch") {
            guard numbers.count >= 3, let l = num(numbers[0], scale: 1), let c = Double(numbers[1]), let h = Double(numbers[2]) else { return nil }
            return RGBColor(oklch: (numbers[0].hasSuffix("%") ? l : l, c, h)).clamped
        }
        if s.hasPrefix("cmyk") {
            guard numbers.count >= 4, let c = num(numbers[0], scale: 100), let m = num(numbers[1], scale: 100),
                  let y = num(numbers[2], scale: 100), let k = num(numbers[3], scale: 100) else { return nil }
            return RGBColor(c: c, m: m, y: y, k: k)
        }
        guard numbers.count >= 3, let r = num(numbers[0], scale: 255), let g = num(numbers[1], scale: 255), let b = num(numbers[2], scale: 255) else { return nil }
        // Values all ≤ 1 with a decimal point: treat as 0…1 components (SwiftUI/UIKit style).
        let unit = [numbers[0], numbers[1], numbers[2]].allSatisfy { $0.contains(".") && (Double($0) ?? 2) <= 1 }
        let a = numbers.count > 3 ? (num(numbers[3], scale: 1) ?? 1) : 1
        if unit { return RGBColor(r: Double(numbers[0])!, g: Double(numbers[1])!, b: Double(numbers[2])!, a: a) }
        return RGBColor(r: r, g: g, b: b, a: a)
    }
}

// MARK: - Harmonies, scales, blindness

public enum ColorHarmony: String, CaseIterable, Codable, Sendable, Identifiable {
    case complementary, analogous, triadic, splitComplementary, tetradic, monochromatic
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .complementary: "Complementary"
        case .analogous: "Analogous"
        case .triadic: "Triadic"
        case .splitComplementary: "Split complementary"
        case .tetradic: "Tetradic"
        case .monochromatic: "Monochromatic"
        }
    }

    public func colors(for c: RGBColor) -> [RGBColor] {
        switch self {
        case .complementary: return [c, c.rotated(180)]
        case .analogous: return [c.rotated(-30), c, c.rotated(30)]
        case .triadic: return [c, c.rotated(120), c.rotated(240)]
        case .splitComplementary: return [c, c.rotated(150), c.rotated(210)]
        case .tetradic: return [c, c.rotated(90), c.rotated(180), c.rotated(270)]
        case .monochromatic:
            let h = c.hsl
            return [0.25, 0.4, h.l, 0.7, 0.85].map { RGBColor(h: h.h, s: h.s, l: $0) }
        }
    }
}

public enum ColorScale {
    /// Tints (towards white) and shades (towards black), 50…950 like design systems, computed in OKLCH.
    public static func steps(for c: RGBColor) -> [(String, RGBColor)] {
        let base = c.oklch
        let lightness: [(String, Double)] = [("50", 0.97), ("100", 0.93), ("200", 0.87), ("300", 0.79), ("400", 0.70),
                                             ("500", 0.62), ("600", 0.54), ("700", 0.46), ("800", 0.38), ("900", 0.30), ("950", 0.22)]
        return lightness.map { item -> (String, RGBColor) in
            let (name, l) = item
            // Reduce chroma near white and black so colors stay in gamut.
            let chroma = base.c * min(1, (1 - abs(l - 0.6) / 0.45))
            return (name, RGBColor(oklch: (l, max(0, chroma), base.h)).clamped)
        }
    }
}

public enum VisionSimulation: String, CaseIterable, Sendable, Identifiable {
    case normal, protanopia, deuteranopia, tritanopia, achromatopsia
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .normal: "Normal vision"
        case .protanopia: "Protanopia (no red)"
        case .deuteranopia: "Deuteranopia (no green)"
        case .tritanopia: "Tritanopia (no blue)"
        case .achromatopsia: "Achromatopsia (no color)"
        }
    }

    /// Machado, Oliveira and Fernandes (2009), severity 1, applied in linear RGB.
    var matrix: [Double] {
        switch self {
        case .normal: [1, 0, 0, 0, 1, 0, 0, 0, 1]
        case .protanopia: [0.152286, 1.052583, -0.204868, 0.114503, 0.786281, 0.099216, -0.003882, -0.048116, 1.051998]
        case .deuteranopia: [0.367322, 0.860646, -0.227968, 0.280085, 0.672501, 0.047413, -0.011820, 0.042940, 0.968881]
        case .tritanopia: [1.255528, -0.076749, -0.178779, -0.078411, 0.930809, 0.147602, 0.004733, 0.691367, 0.303900]
        case .achromatopsia: [0.2126, 0.7152, 0.0722, 0.2126, 0.7152, 0.0722, 0.2126, 0.7152, 0.0722]
        }
    }

    public func apply(_ c: RGBColor) -> RGBColor {
        let (r, g, b) = c.linear
        let m = matrix
        return RGBColor(linear: (m[0] * r + m[1] * g + m[2] * b, m[3] * r + m[4] * g + m[5] * b, m[6] * r + m[7] * g + m[8] * b), a: c.a).clamped
    }
}

// MARK: - Palette export

public struct ColorPalette: Codable, Hashable, Sendable {
    public var name: String
    public var colors: [String]   // hex
    public init(name: String, colors: [String]) { self.name = name; self.colors = colors }

    public var rgbColors: [RGBColor] { colors.compactMap(RGBColor.init(hex:)) }

    public var css: String {
        ":root {\n" + rgbColors.enumerated().map { "  --\(slug)-\($0.offset + 1): \($0.element.hex);" }.joined(separator: "\n") + "\n}\n"
    }

    public var json: String {
        let items = rgbColors.map { c -> String in
            let (r, g, b) = c.rgb255
            return "    { \"hex\": \"\(c.hex)\", \"rgb\": [\(r), \(g), \(b)] }"
        }
        return "{\n  \"name\": \(JSONWriter.quote(name)),\n  \"colors\": [\n" + items.joined(separator: ",\n") + "\n  ]\n}\n"
    }

    var slug: String {
        let s = name.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return s.isEmpty ? "color" : s
    }

    /// Adobe Swatch Exchange (version 1.0), RGB swatches.
    public var ase: Data {
        var d = Data("ASEF".utf8)
        func u16(_ v: UInt16) { d.append(UInt8(v >> 8)); d.append(UInt8(v & 0xFF)) }
        func u32(_ v: UInt32) { for s in [24, 16, 8, 0] { d.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
        func f32(_ v: Float) { u32(v.bitPattern) }
        u16(1); u16(0)
        let cols = rgbColors
        u32(UInt32(cols.count))
        for c in cols {
            let name = Array(c.hex.utf16) + [0]
            u16(0x0001)
            let length = 2 + name.count * 2 + 4 + 12 + 2
            u32(UInt32(length))
            u16(UInt16(name.count))
            for unit in name { u16(unit) }
            d.append(contentsOf: Array("RGB ".utf8))
            let k = c.clamped
            f32(Float(k.r)); f32(Float(k.g)); f32(Float(k.b))
            u16(2) // normal swatch
        }
        return d
    }
}
