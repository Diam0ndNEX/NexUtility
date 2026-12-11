import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins

/// Which kind of code to make.
public enum CodeSymbology: String, Codable, CaseIterable, Sendable, Identifiable {
    case qr, aztec, pdf417, code128, ean13
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .qr: "QR Code"
        case .aztec: "Aztec"
        case .pdf417: "PDF417"
        case .code128: "Code 128"
        case .ean13: "EAN-13"
        }
    }
    public var isLinear: Bool { self == .code128 || self == .ean13 }
    /// Recommended empty margin around the code, in modules.
    public var quietZone: Int {
        switch self {
        case .qr: 4
        case .aztec: 2
        case .pdf417: 2
        case .code128, .ean13: 10
        }
    }
}

public enum CorrectionLevel: String, Codable, CaseIterable, Sendable, Identifiable {
    case L, M, Q, H
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .L: "Low (7%)"
        case .M: "Medium (15%)"
        case .Q: "Quartile (25%)"
        case .H: "High (30%)"
        }
    }
}

public enum CodeError: LocalizedError, Equatable {
    case empty
    case tooLong
    case invalidCharacters(String)
    case invalidEAN
    public var errorDescription: String? {
        switch self {
        case .empty: "Nothing to encode yet."
        case .tooLong: "Too much content for this code type. Shorten it or use a lower error correction."
        case .invalidCharacters(let s): "\(s) can't hold these characters."
        case .invalidEAN: "EAN-13 needs 12 or 13 digits. A 13th digit must be the correct check digit."
        }
    }
}

/// A grid of dark (true) and light modules, with no margin.
public struct CodeMatrix: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var modules: [Bool]

    public init(width: Int, height: Int, modules: [Bool]) {
        self.width = width; self.height = height; self.modules = modules
    }

    public subscript(x: Int, y: Int) -> Bool {
        guard x >= 0, y >= 0, x < width, y < height else { return false }
        return modules[y * width + x]
    }

    public var darkCount: Int { modules.filter { $0 }.count }

    /// QR version from the size (21×21 is version 1).
    public var qrVersion: Int? { width == height && (width - 17) % 4 == 0 ? (width - 17) / 4 : nil }

    /// True when a 7×7 QR finder pattern starts at (x, y).
    public func hasFinder(x: Int, y: Int) -> Bool {
        for dy in 0..<7 { for dx in 0..<7 {
            let ring = max(abs(dx - 3), abs(dy - 3))
            let expected = ring != 2
            if self[x + dx, y + dy] != expected { return false }
        } }
        return true
    }

    public func flippedVertically() -> CodeMatrix {
        var m: [Bool] = []
        for y in (0..<height).reversed() { m += modules[(y * width)..<((y + 1) * width)] }
        return CodeMatrix(width: width, height: height, modules: m)
    }

    /// True when (x, y) is part of one of the three 7×7 finder patterns of a QR code.
    public func isFinder(x: Int, y: Int) -> Bool {
        let inLeft = x < 7, inTop = y < 7, inRight = x >= width - 7, inBottom = y >= height - 7
        return (inLeft && inTop) || (inRight && inTop) || (inLeft && inBottom)
    }
}

public enum CodeGenerator {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    public static func matrix(for payload: String, symbology: CodeSymbology, correction: CorrectionLevel = .M) throws -> CodeMatrix {
        if payload.isEmpty { throw CodeError.empty }
        switch symbology {
        case .ean13:
            return try EAN13.matrix(payload)
        case .qr:
            let f = CIFilter.qrCodeGenerator()
            f.message = Data(payload.utf8)
            f.correctionLevel = correction.rawValue
            var m = try read(f.outputImage)
            // Guard against a bitmap that came out upside down: finders must sit top-left, top-right, bottom-left.
            if !m.hasFinder(x: 0, y: m.height - 7) && m.hasFinder(x: m.width - 7, y: m.height - 7) { m = m.flippedVertically() }
            return m
        case .aztec:
            let f = CIFilter.aztecCodeGenerator()
            f.message = Data(payload.utf8)
            let pct: [CorrectionLevel: Float] = [.L: 10, .M: 23, .Q: 33, .H: 50]
            f.correctionLevel = pct[correction] ?? 23
            return try read(f.outputImage)
        case .pdf417:
            let f = CIFilter.pdf417BarcodeGenerator()
            f.message = Data(payload.utf8)
            return try read(f.outputImage)
        case .code128:
            guard let data = payload.data(using: .ascii), payload.unicodeScalars.allSatisfy({ $0.value < 128 }) else {
                throw CodeError.invalidCharacters("Code 128")
            }
            let f = CIFilter.code128BarcodeGenerator()
            f.message = data
            f.quietSpace = 0
            return try read(f.outputImage, collapseRows: true)
        }
    }

    /// Reads the black and white pixels the Core Image filter made, trimmed to the dark area.
    static func read(_ image: CIImage?, collapseRows: Bool = false) throws -> CodeMatrix {
        guard let raw = image, raw.extent.width > 0, raw.extent.height > 0, raw.extent.width < 10_000 else { throw CodeError.tooLong }
        // Some generators leave the light modules transparent; put them on white first.
        let image = raw.composited(over: CIImage(color: .white).cropped(to: raw.extent))
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var pixels = [UInt8](repeating: 255, count: w * h)
        pixels.withUnsafeMutableBytes { buf in
            context.render(image, toBitmap: buf.baseAddress!, rowBytes: w, bounds: image.extent,
                           format: .L8, colorSpace: nil)
        }
        // Core Image rows start at the bottom; the bitmap starts at the top, which is what we want.
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where pixels[y * w + x] < 128 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= minX, maxY >= minY else { throw CodeError.tooLong }
        if collapseRows {
            let row = (minX...maxX).map { pixels[minY * w + $0] < 128 }
            return CodeMatrix(width: row.count, height: 1, modules: row)
        }
        var mods: [Bool] = []
        mods.reserveCapacity((maxX - minX + 1) * (maxY - minY + 1))
        for y in minY...maxY { for x in minX...maxX { mods.append(pixels[y * w + x] < 128) } }
        return CodeMatrix(width: maxX - minX + 1, height: maxY - minY + 1, modules: mods)
    }
}

/// EAN-13 (and UPC-A, which is EAN-13 with a leading 0).
public enum EAN13 {
    static let l = ["0001101", "0011001", "0010011", "0111101", "0100011", "0110001", "0101111", "0111011", "0110111", "0001011"]
    static let g = ["0100111", "0110011", "0011011", "0100001", "0011101", "0111001", "0000101", "0010001", "0001001", "0010111"]
    static let r = ["1110010", "1100110", "1101100", "1000010", "1011100", "1001110", "1010000", "1000100", "1001000", "1110100"]
    static let parity = ["LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG", "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL"]

    public static func checkDigit(_ twelve: [Int]) -> Int {
        let sum = twelve.enumerated().reduce(0) { acc, e in acc + e.element * (e.offset % 2 == 0 ? 1 : 3) }
        return (10 - sum % 10) % 10
    }

    /// The full 13 digits, adding the check digit when 12 are given. For a UPC-A code, type it with a leading 0.
    public static func normalize(_ s: String) throws -> [Int] {
        let digits = s.filter { !$0.isWhitespace && $0 != "-" }
        guard digits.allSatisfy(\.isNumber) else { throw CodeError.invalidEAN }
        var d = digits.compactMap { $0.wholeNumberValue }
        switch d.count {
        case 12:
            d.append(checkDigit(d))
        case 13:
            guard checkDigit(Array(d.prefix(12))) == d[12] else { throw CodeError.invalidEAN }
        default: throw CodeError.invalidEAN
        }
        return d
    }

    public static func bits(_ s: String) throws -> String {
        let d = try normalize(s)
        let p = parity[d[0]]
        var out = "101"
        for i in 1...6 {
            let digit = d[i]
            out += p[p.index(p.startIndex, offsetBy: i - 1)] == "L" ? l[digit] : g[digit]
        }
        out += "01010"
        for i in 7...12 { out += r[d[i]] }
        out += "101"
        return out
    }

    public static func matrix(_ s: String) throws -> CodeMatrix {
        let b = try bits(s)
        return CodeMatrix(width: b.count, height: 1, modules: b.map { $0 == "1" })
    }

    public static func digits(_ s: String) -> String? {
        (try? normalize(s)).map { $0.map(String.init).joined() }
    }
}
