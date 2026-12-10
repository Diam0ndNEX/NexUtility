import Foundation

public enum BitWidth: Int, Codable, CaseIterable, Sendable, Identifiable {
    case w8 = 8, w16 = 16, w32 = 32, w64 = 64
    public var id: Int { rawValue }
    public var mask: UInt64 { rawValue == 64 ? .max : (UInt64(1) << UInt64(rawValue)) - 1 }
}

public enum BaseConverter {
    /// Parses `text` in `base` into raw bits of the given width. Accepts 0x/0b/0o prefixes, _ and spaces,
    /// and a leading minus sign (stored as two's complement).
    public static func parse(_ text: String, base: Int, width: BitWidth) throws -> UInt64 {
        var s = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: "")
        var negative = false
        if s.hasPrefix("-") { negative = true; s.removeFirst() }
        let lower = s.lowercased()
        var b = base
        if lower.hasPrefix("0x") { b = 16; s = String(s.dropFirst(2)) }
        else if lower.hasPrefix("0b") && base != 16 { b = 2; s = String(s.dropFirst(2)) }
        else if lower.hasPrefix("0o") { b = 8; s = String(s.dropFirst(2)) }
        guard !s.isEmpty else { throw CodecError("Type a number.") }
        guard let magnitude = UInt64(s, radix: b) else {
            if s.allSatisfy({ $0.isHexDigit || $0.isLetter }) && UInt64(s.prefix(1), radix: b) != nil {
                throw CodecError("This number is too big for 64 bits.")
            }
            throw CodecError("“\(s)” isn't a valid base-\(b) number.")
        }
        if negative {
            let limit: UInt64 = width == .w64 ? UInt64(Int64.max) + 1 : UInt64(1) << UInt64(width.rawValue - 1)
            guard magnitude <= limit else { throw CodecError("-\(s) doesn't fit in \(width.rawValue) signed bits.") }
            return (~magnitude &+ 1) & width.mask
        }
        guard magnitude <= width.mask else { throw CodecError("This needs more than \(width.rawValue) bits. Pick a wider size.") }
        return magnitude
    }

    public static func signed(_ bits: UInt64, width: BitWidth) -> Int64 {
        let shift = UInt64(64 - width.rawValue)
        return Int64(bitPattern: bits << shift) >> Int64(shift)
    }

    public static func string(_ bits: UInt64, base: Int, width: BitWidth, signed isSigned: Bool, grouped: Bool = false) -> String {
        if base == 10 {
            return isSigned ? String(signed(bits, width: width)) : String(bits)
        }
        var s = String(bits, radix: base, uppercase: true)
        if base == 2 {
            s = String(repeating: "0", count: max(0, width.rawValue - s.count)) + s
            if grouped { s = group(s, 4) }
        } else if base == 16 {
            s = String(repeating: "0", count: max(0, width.rawValue / 4 - s.count)) + s
            if grouped { s = group(s, 4) }
        }
        return s
    }

    static func group(_ s: String, _ n: Int) -> String {
        var out = ""
        for (i, c) in s.enumerated() {
            if i > 0 && (s.count - i) % n == 0 { out.append(" ") }
            out.append(c)
        }
        return out
    }

    // MARK: IEEE 754

    public struct FloatParts: Sendable, Equatable {
        public let sign: UInt64
        public let exponent: UInt64
        public let mantissa: UInt64
        public let exponentBits: Int
        public let mantissaBits: Int
        public let hex: String
        public let unbiasedExponent: Int
        public let kind: String
        public let exactValue: String
    }

    public static func float64(_ d: Double) -> FloatParts {
        let bits = d.bitPattern
        return parts(bits: bits, expBits: 11, manBits: 52, bias: 1023, hex: String(format: "%016llX", bits), kind: kind(d), exact: exact(d))
    }

    public static func float32(_ f: Float) -> FloatParts {
        let bits = UInt64(f.bitPattern)
        return parts(bits: bits, expBits: 8, manBits: 23, bias: 127, hex: String(format: "%08X", UInt32(bits)), kind: kind(Double(f)), exact: exact(Double(f)))
    }

    static func parts(bits: UInt64, expBits: Int, manBits: Int, bias: Int, hex: String, kind: String, exact: String) -> FloatParts {
        let man = bits & ((1 << UInt64(manBits)) - 1)
        let exp = (bits >> UInt64(manBits)) & ((1 << UInt64(expBits)) - 1)
        let sign = bits >> UInt64(manBits + expBits) & 1
        let unbiased = exp == 0 ? 1 - bias : Int(exp) - bias
        return FloatParts(sign: sign, exponent: exp, mantissa: man, exponentBits: expBits, mantissaBits: manBits, hex: hex,
                          unbiasedExponent: unbiased, kind: kind, exactValue: exact)
    }

    static func kind(_ d: Double) -> String {
        if d.isNaN { return "NaN" }
        if d.isInfinite { return d < 0 ? "−Infinity" : "Infinity" }
        if d == 0 { return d.sign == .minus ? "Negative zero" : "Zero" }
        if d.isSubnormal { return "Subnormal" }
        return "Normal"
    }

    static func exact(_ d: Double) -> String {
        guard d.isFinite else { return kind(d) }
        return String(format: "%.17g", d)
    }
}
