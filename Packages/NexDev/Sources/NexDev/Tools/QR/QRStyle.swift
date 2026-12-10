import Foundation
import CoreGraphics

public enum ModuleShape: String, Codable, CaseIterable, Sendable, Identifiable {
    case square, rounded, dots, smallSquares, diamond, connected, horizontal, vertical
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .square: "Square"
        case .rounded: "Rounded"
        case .dots: "Dots"
        case .smallSquares: "Small squares"
        case .diamond: "Diamonds"
        case .connected: "Fluid"
        case .horizontal: "Horizontal lines"
        case .vertical: "Vertical lines"
        }
    }
}

public enum EyeShape: String, Codable, CaseIterable, Sendable, Identifiable {
    case square, rounded, circle, leaf
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

public enum FillKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case solid, linear, radial
    public var id: String { rawValue }
    public var title: String { self == .solid ? "Solid" : self == .linear ? "Linear gradient" : "Radial gradient" }
}

/// Everything about how a code looks. Colors are hex strings so the style survives sync and presets.
public struct CodeStyle: Codable, Hashable, Sendable {
    public var symbology: CodeSymbology = .qr
    public var correction: CorrectionLevel = .M
    public var moduleShape: ModuleShape = .square
    public var eyeFrame: EyeShape = .square
    public var eyeBall: EyeShape = .square
    public var fill: FillKind = .solid
    public var foreground = "#000000"
    public var foreground2 = "#2563EB"
    public var gradientAngle = 45.0
    public var customEyeColor = false
    public var eyeColor = "#000000"
    public var background = "#FFFFFF"
    public var transparentBackground = false
    public var quietZone = 4
    public var cornerRadius = 0.0
    public var caption = ""
    public var captionBelow = true
    public var logoPNG: Data?
    public var logoScale = 0.22
    public var clearBehindLogo = true

    public init() {}

    /// Error correction actually used: a logo covers modules, so it always needs High.
    public var effectiveCorrection: CorrectionLevel { logoPNG != nil && symbology == .qr ? .H : correction }
}

/// Builds the shapes of a code in module units (1 module = 1 point, origin top-left, y down),
/// so the same paths draw on screen, into PNG and PDF, and turn into SVG.
public struct CodeGeometry {
    public let matrix: CodeMatrix
    public let style: CodeStyle
    /// Height of a linear barcode, in modules.
    public var barHeight: Double { style.symbology == .ean13 ? 69 : 50 }

    public init(matrix: CodeMatrix, style: CodeStyle) {
        self.matrix = matrix; self.style = style
    }

    public var symbolSize: CGSize {
        matrix.height == 1 ? CGSize(width: Double(matrix.width), height: barHeight) : CGSize(width: Double(matrix.width), height: Double(matrix.height))
    }

    var hasEyes: Bool { style.symbology == .qr && matrix.width >= 21 }

    /// Region covered by the logo, in module units, or nil.
    public var logoRect: CGRect? {
        guard style.logoPNG != nil, !matrix.isLinear else { return nil }
        let side = (Double(matrix.width) * min(max(style.logoScale, 0.1), 0.3)).rounded()
        let s = max(3, side + (Double(matrix.width) - side).truncatingRemainder(dividingBy: 2))
        let o = (Double(matrix.width) - s) / 2
        return CGRect(x: o, y: (Double(matrix.height) - s) / 2, width: s, height: s)
    }

    private func isCleared(_ x: Int, _ y: Int) -> Bool {
        guard style.clearBehindLogo, let r = logoRect else { return false }
        return r.insetBy(dx: -0.5, dy: -0.5).contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
    }

    private func dark(_ x: Int, _ y: Int) -> Bool {
        matrix[x, y] && !(hasEyes && matrix.isFinder(x: x, y: y)) && !isCleared(x, y)
    }

    /// Data modules (everything except the three finder patterns).
    public var dataPath: CGPath {
        let p = CGMutablePath()
        if matrix.height == 1 {
            // Linear: merge runs of bars.
            var x = 0
            while x < matrix.width {
                if matrix[x, 0] {
                    var end = x
                    while end + 1 < matrix.width && matrix[end + 1, 0] { end += 1 }
                    p.addRect(CGRect(x: Double(x), y: 0, width: Double(end - x + 1), height: barHeight))
                    x = end + 1
                } else { x += 1 }
            }
            return p
        }
        let square = !(style.symbology == .qr || style.symbology == .aztec)
        let shape: ModuleShape = square ? .square : style.moduleShape
        switch shape {
        case .horizontal, .vertical:
            let horizontal = shape == .horizontal
            let outer = horizontal ? matrix.height : matrix.width
            let inner = horizontal ? matrix.width : matrix.height
            for a in 0..<outer {
                var b = 0
                while b < inner {
                    let (x, y) = horizontal ? (b, a) : (a, b)
                    if dark(x, y) {
                        var end = b
                        while end + 1 < inner {
                            let (nx, ny) = horizontal ? (end + 1, a) : (a, end + 1)
                            if !dark(nx, ny) { break }
                            end += 1
                        }
                        let len = Double(end - b + 1)
                        let r = horizontal ? CGRect(x: Double(b) + 0.1, y: Double(a) + 0.1, width: len - 0.2, height: 0.8)
                                           : CGRect(x: Double(a) + 0.1, y: Double(b) + 0.1, width: 0.8, height: len - 0.2)
                        p.addRoundedRect(in: r, cornerWidth: 0.4, cornerHeight: 0.4)
                        b = end + 1
                    } else { b += 1 }
                }
            }
        default:
            for y in 0..<matrix.height { for x in 0..<matrix.width where dark(x, y) {
                let r = CGRect(x: Double(x), y: Double(y), width: 1, height: 1)
                switch shape {
                case .square: p.addRect(r)
                case .rounded: p.addRoundedRect(in: r.insetBy(dx: 0.04, dy: 0.04), cornerWidth: 0.32, cornerHeight: 0.32)
                case .dots: p.addEllipse(in: r.insetBy(dx: 0.08, dy: 0.08))
                case .smallSquares: p.addRect(r.insetBy(dx: 0.14, dy: 0.14))
                case .diamond:
                    p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                    p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.midY)); p.closeSubpath()
                case .connected:
                    p.addEllipse(in: r)
                    if dark(x + 1, y) { p.addRect(CGRect(x: r.midX, y: r.minY, width: 1, height: 1)) }
                    if dark(x, y + 1) { p.addRect(CGRect(x: r.minX, y: r.midY, width: 1, height: 1)) }
                default: p.addRect(r)
                }
            } }
        }
        return p
    }

    /// Top-left corners of the three finder patterns, with which corner points outwards.
    var eyes: [(origin: CGPoint, corner: Int)] {
        guard hasEyes else { return [] }
        let n = Double(matrix.width)
        return [(origin: CGPoint(x: 0, y: 0), corner: 0), (origin: CGPoint(x: n - 7, y: 0), corner: 1), (origin: CGPoint(x: 0, y: n - 7), corner: 3)]
    }

    /// Outer 7×7 rings of the finder patterns. Fill with even-odd.
    public var eyeFramePath: CGPath {
        let p = CGMutablePath()
        for eye in eyes {
            let outer = CGRect(origin: eye.origin, size: CGSize(width: 7, height: 7))
            Self.add(style.eyeFrame, rect: outer, outward: eye.corner, to: p, scale: 1)
            Self.add(style.eyeFrame, rect: outer.insetBy(dx: 1, dy: 1), outward: eye.corner, to: p, scale: 5.0 / 7.0)
        }
        return p
    }

    /// The 3×3 centers of the finder patterns.
    public var eyeBallPath: CGPath {
        let p = CGMutablePath()
        for eye in eyes {
            let r = CGRect(x: eye.origin.x + 2, y: eye.origin.y + 2, width: 3, height: 3)
            Self.add(style.eyeBall, rect: r, outward: eye.corner, to: p, scale: 3.0 / 7.0)
        }
        return p
    }

    /// corner: 0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left (the one pointing away from the center).
    static func add(_ shape: EyeShape, rect r: CGRect, outward corner: Int, to p: CGMutablePath, scale: Double) {
        switch shape {
        case .square: p.addRect(r)
        case .circle: p.addEllipse(in: r)
        case .rounded:
            let rad = r.width * 0.28
            p.addRoundedRect(in: r, cornerWidth: rad, cornerHeight: rad)
        case .leaf:
            var radii = Array(repeating: r.width * 0.5, count: 4)
            radii[(corner + 2) % 4] = r.width * 0.08   // sharp corner faces the center of the code
            addRoundedRect(p, r, radii)
        }
    }

    /// Rounded rectangle with its own radius per corner (tl, tr, br, bl).
    static func addRoundedRect(_ p: CGMutablePath, _ r: CGRect, _ radii: [CGFloat]) {
        let tl = radii[0], tr = radii[1], br = radii[2], bl = radii[3]
        p.move(to: CGPoint(x: r.minX + tl, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - tr, y: r.minY))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + tr), radius: tr)
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - br))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - br, y: r.maxY), radius: br)
        p.addLine(to: CGPoint(x: r.minX + bl, y: r.maxY))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - bl), radius: bl)
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + tl))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + tl, y: r.minY), radius: tl)
        p.closeSubpath()
    }
}

extension CodeMatrix {
    var isLinear: Bool { height == 1 }
}

/// Turns a CGPath into SVG path data.
public enum SVGPath {
    public static func data(_ path: CGPath, offset: CGPoint = .zero, scale: Double = 1) -> String {
        var out = ""
        func f(_ v: CGFloat, _ o: CGFloat) -> String {
            let n = (Double(v) * scale + Double(o) * scale)
            let r = (n * 1000).rounded() / 1000
            return r == r.rounded() ? String(Int(r)) : String(r)
        }
        func pt(_ p: CGPoint) -> String { "\(f(p.x, offset.x)) \(f(p.y, offset.y))" }
        path.applyWithBlock { el in
            let e = el.pointee
            switch e.type {
            case .moveToPoint: out += "M\(pt(e.points[0]))"
            case .addLineToPoint: out += "L\(pt(e.points[0]))"
            case .addQuadCurveToPoint: out += "Q\(pt(e.points[0])) \(pt(e.points[1]))"
            case .addCurveToPoint: out += "C\(pt(e.points[0])) \(pt(e.points[1])) \(pt(e.points[2]))"
            case .closeSubpath: out += "Z"
            @unknown default: break
            }
        }
        return out
    }
}
