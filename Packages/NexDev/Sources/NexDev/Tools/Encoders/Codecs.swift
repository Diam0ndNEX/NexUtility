import Foundation

public enum TextCharset: String, Codable, CaseIterable, Sendable, Identifiable {
    case utf8, utf16, latin1
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .utf8: "UTF-8"
        case .utf16: "UTF-16"
        case .latin1: "Latin-1"
        }
    }
    var encoding: String.Encoding {
        switch self {
        case .utf8: .utf8
        case .utf16: .utf16BigEndian
        case .latin1: .isoLatin1
        }
    }
    func data(_ s: String) throws -> Data {
        guard let d = s.data(using: encoding, allowLossyConversion: false) else {
            throw CodecError("This text has characters \(title) can't store. Use UTF-8.")
        }
        return d
    }
    func string(_ d: Data) throws -> String {
        if let s = String(data: d, encoding: encoding) { return s }
        throw CodecError("The decoded bytes aren't valid \(title) text. Try another character set, or decode to a file.")
    }
}

public struct CodecError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Every encoding the Encoder suite offers.
public enum Codec: String, Codable, CaseIterable, Sendable, Identifiable {
    case base64, base64url, base32, hex, url, urlForm, html, unicode, quotedPrintable, punycode, rot13, binary, octal, morse

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .base64: "Base64"
        case .base64url: "Base64URL"
        case .base32: "Base32"
        case .hex: "Hex"
        case .url: "URL encoding"
        case .urlForm: "URL form (+ for spaces)"
        case .html: "HTML entities"
        case .unicode: "Unicode escapes"
        case .quotedPrintable: "Quoted-printable"
        case .punycode: "Punycode (domains)"
        case .rot13: "ROT13"
        case .binary: "Binary"
        case .octal: "Octal"
        case .morse: "Morse code"
        }
    }

    /// Encodings that work on bytes (and so depend on the character set).
    public var usesBytes: Bool {
        switch self {
        case .base64, .base64url, .base32, .hex, .quotedPrintable, .binary, .octal: true
        default: false
        }
    }

    public var supportsWrap: Bool { self == .base64 }

    public func encode(_ text: String, charset: TextCharset = .utf8, wrap: Int = 0) throws -> String {
        switch self {
        case .base64:
            let s = try charset.data(text).base64EncodedString()
            return wrap > 0 ? Codecs.wrap(s, every: wrap) : s
        case .base64url: return Codecs.base64URL(try charset.data(text))
        case .base32: return Codecs.base32Encode(try charset.data(text))
        case .hex: return try charset.data(text).map { String(format: "%02x", $0) }.joined()
        case .url: return Codecs.percentEncode(text, form: false)
        case .urlForm: return Codecs.percentEncode(text, form: true)
        case .html: return HTMLEntities.encode(text)
        case .unicode: return Codecs.unicodeEscape(text)
        case .quotedPrintable: return Codecs.qpEncode(try charset.data(text))
        case .punycode: return try Punycode.encodeDomain(text)
        case .rot13: return Codecs.rot13(text)
        case .binary: return try charset.data(text).map { Codecs.pad(String($0, radix: 2), 8) }.joined(separator: " ")
        case .octal: return try charset.data(text).map { Codecs.pad(String($0, radix: 8), 3) }.joined(separator: " ")
        case .morse: return Morse.encode(text)
        }
    }

    public func decode(_ text: String, charset: TextCharset = .utf8) throws -> String {
        switch self {
        case .base64, .base64url, .base32, .hex, .quotedPrintable, .binary, .octal:
            return try charset.string(try decodeBytes(text))
        case .url: return try Codecs.percentDecode(text, form: false)
        case .urlForm: return try Codecs.percentDecode(text, form: true)
        case .html: return HTMLEntities.decode(text)
        case .unicode: return try Codecs.unicodeUnescape(text)
        case .punycode: return try Punycode.decodeDomain(text)
        case .rot13: return Codecs.rot13(text)
        case .morse: return try Morse.decode(text)
        }
    }

    /// Raw bytes for byte encodings (used to decode Base64 into a file).
    public func decodeBytes(_ text: String) throws -> Data {
        switch self {
        case .base64, .base64url: return try Codecs.base64Decode(text)
        case .base32: return try Codecs.base32Decode(text)
        case .hex: return try Codecs.hexDecode(text)
        case .quotedPrintable: return try Codecs.qpDecode(text)
        case .binary: return try Codecs.radixDecode(text, radix: 2, name: "binary")
        case .octal: return try Codecs.radixDecode(text, radix: 8, name: "octal")
        default: return Data(try decode(text).utf8)
        }
    }

    /// Best guesses for what a pasted string is, most likely first.
    public static func detect(_ raw: String) -> [Codec] {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return [] }
        var out: [Codec] = []
        let compact = s.filter { !$0.isWhitespace }
        if s.allSatisfy({ "01 \n".contains($0) }), compact.count % 8 == 0, compact.count >= 8 { out.append(.binary) }
        if s.allSatisfy({ ".-/ \n_|".contains($0) }), s.contains(where: { $0 == "." || $0 == "-" }) { out.append(.morse) }
        if compact.count % 2 == 0, compact.count >= 2, compact.allSatisfy(\.isHexDigit), compact.contains(where: \.isNumber) { out.append(.hex) }
        if s.range(of: "%[0-9A-Fa-f]{2}", options: .regularExpression) != nil { out.append(s.contains("+") && !s.contains("%2B") ? .urlForm : .url) }
        if s.range(of: "&(#[0-9]+|#x[0-9A-Fa-f]+|[A-Za-z]{2,8});", options: .regularExpression) != nil { out.append(.html) }
        if s.range(of: "\\\\u\\{?[0-9A-Fa-f]{2,6}", options: .regularExpression) != nil || s.contains("\\x") { out.append(.unicode) }
        if s.lowercased().contains("xn--") { out.append(.punycode) }
        if s.range(of: "=[0-9A-F]{2}", options: .regularExpression) != nil, !out.contains(.url) { out.append(.quotedPrintable) }
        if compact.count >= 8, compact.allSatisfy({ ("A"..."Z").contains($0) || ("2"..."7").contains($0) || $0 == "=" }),
           let d = try? Codecs.base32Decode(compact), String(data: d, encoding: .utf8) != nil { out.append(.base32) }
        if compact.count >= 4, let d = try? Codecs.base64Decode(compact), !d.isEmpty {
            let looksURL = compact.contains("-") || compact.contains("_")
            if String(data: d, encoding: .utf8) != nil || compact.count >= 16 { out.append(looksURL ? .base64url : .base64) }
        }
        return out
    }
}

public enum Codecs {
    static func pad(_ s: String, _ n: Int) -> String { String(repeating: "0", count: max(0, n - s.count)) + s }

    static func wrap(_ s: String, every n: Int) -> String {
        var out = "", i = 0
        for c in s { if i > 0 && i % n == 0 { out.append("\n") }; out.append(c); i += 1 }
        return out
    }

    // Base64

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Accepts standard and URL alphabets, missing padding, whitespace and line breaks; also a data: URI.
    public static func base64Decode(_ text: String) throws -> Data {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("data:"), let comma = s.firstIndex(of: ",") { s = String(s[s.index(after: comma)...]) }
        s = s.filter { !$0.isWhitespace }.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s.append("=") }
        guard let d = Data(base64Encoded: s) else { throw CodecError("This isn't valid Base64.") }
        return d
    }

    // Base32 (RFC 4648)

    static let b32 = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    public static func base32Encode(_ data: Data) -> String {
        var out = "", buffer = 0, bits = 0
        for byte in data {
            buffer = (buffer << 8) | Int(byte); bits += 8
            while bits >= 5 { out.append(b32[(buffer >> (bits - 5)) & 31]); bits -= 5 }
        }
        if bits > 0 { out.append(b32[(buffer << (5 - bits)) & 31]) }
        while out.count % 8 != 0 { out.append("=") }
        return out
    }

    public static func base32Decode(_ text: String) throws -> Data {
        let s = text.uppercased().filter { !$0.isWhitespace && $0 != "=" }
        var out = Data(), buffer = 0, bits = 0
        for c in s {
            guard let v = b32.firstIndex(of: c) else { throw CodecError("“\(c)” isn't a Base32 character.") }
            buffer = ((buffer << 5) | v) & 0xFFFF; bits += 5
            if bits >= 8 { out.append(UInt8((buffer >> (bits - 8)) & 0xFF)); bits -= 8 }
        }
        return out
    }

    // Hex and radix

    public static func hexDecode(_ text: String) throws -> Data {
        var s = text.filter { !$0.isWhitespace && $0 != ":" && $0 != "," }
        s = s.replacingOccurrences(of: "0x", with: "").replacingOccurrences(of: "0X", with: "").replacingOccurrences(of: "\\x", with: "")
        guard s.count % 2 == 0 else { throw CodecError("Hex needs an even number of digits.") }
        var out = Data(capacity: s.count / 2)
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { throw CodecError("“\(s[i..<j])” isn't a hex byte.") }
            out.append(b); i = j
        }
        return out
    }

    static func radixDecode(_ text: String, radix: Int, name: String) throws -> Data {
        let parts = text.split(whereSeparator: { $0.isWhitespace || $0 == "," })
        var tokens: [Substring] = parts
        // Binary without spaces: split into bytes.
        if radix == 2, parts.count == 1, let only = parts.first, only.count > 8, only.count % 8 == 0 {
            tokens = stride(from: 0, to: only.count, by: 8).map {
                only[only.index(only.startIndex, offsetBy: $0)..<only.index(only.startIndex, offsetBy: $0 + 8)]
            }
        }
        return Data(try tokens.map { t -> UInt8 in
            guard let b = UInt8(t, radix: radix) else { throw CodecError("“\(t)” isn't a \(name) byte (0–255).") }
            return b
        })
    }

    // Percent encoding

    static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    public static func percentEncode(_ s: String, form: Bool) -> String {
        let e = s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
        return form ? e.replacingOccurrences(of: "%20", with: "+") : e
    }

    public static func percentDecode(_ s: String, form: Bool) throws -> String {
        let t = form ? s.replacingOccurrences(of: "+", with: " ") : s
        guard let d = t.removingPercentEncoding else { throw CodecError("This has a broken % sequence (it must be % and two hex digits of valid UTF-8).") }
        return d
    }

    // Unicode escapes

    /// Non-ASCII as \uXXXX (surrogate pairs above the BMP, like JSON and JavaScript).
    public static func unicodeEscape(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            if u.isASCII && u.value >= 0x20 && u.value != 0x5C { out.unicodeScalars.append(u); continue }
            if u.value == 0x5C { out += "\\\\"; continue }
            for unit in String(u).utf16 { out += String(format: "\\u%04X", unit) }
        }
        return out
    }

    /// Understands \uXXXX (with surrogate pairs), \u{1F600}, \U0001F600, \xNN, \n \t \r \" \\ and U+XXXX.
    public static func unicodeUnescape(_ s: String) throws -> String {
        var out = String.UnicodeScalarView()
        let chars = Array(s.unicodeScalars)
        var i = 0
        var pendingHigh: UInt32?
        func hex(_ start: Int, _ count: Int) -> UInt32? {
            guard start + count <= chars.count else { return nil }
            return UInt32(String(String.UnicodeScalarView(chars[start..<start + count])), radix: 16)
        }
        func emit(_ v: UInt32) throws {
            if (0xD800...0xDBFF).contains(v) { pendingHigh = v; return }
            if (0xDC00...0xDFFF).contains(v) {
                guard let h = pendingHigh else { throw CodecError("A low surrogate \\u\(String(v, radix: 16)) has no high surrogate before it.") }
                pendingHigh = nil
                let combined = 0x10000 + ((h - 0xD800) << 10) + (v - 0xDC00)
                if let u = Unicode.Scalar(combined) { out.append(u) }
                return
            }
            guard let u = Unicode.Scalar(v) else { throw CodecError("U+\(String(v, radix: 16, uppercase: true)) isn't a valid character.") }
            out.append(u)
        }
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count {
                let n = chars[i + 1]
                switch n {
                case "u":
                    if i + 2 < chars.count, chars[i + 2] == "{", let close = chars[(i + 3)...].firstIndex(of: "}"),
                       let v = UInt32(String(String.UnicodeScalarView(chars[(i + 3)..<close])), radix: 16) {
                        try emit(v); i = close + 1; continue
                    }
                    if let v = hex(i + 2, 4) { try emit(v); i += 6; continue }
                case "U": if let v = hex(i + 2, 8) { try emit(v); i += 10; continue }
                case "x": if let v = hex(i + 2, 2) { try emit(v); i += 4; continue }
                case "n": out.append("\n"); i += 2; continue
                case "t": out.append("\t"); i += 2; continue
                case "r": out.append("\r"); i += 2; continue
                case "\"", "'", "\\", "/": out.append(n); i += 2; continue
                default: break
                }
            }
            if c == "U", i + 1 < chars.count, chars[i + 1] == "+" {
                var j = i + 2
                while j < chars.count, j < i + 8, chars[j].properties.isASCIIHexDigit { j += 1 }
                if j - (i + 2) >= 4, let v = hex(i + 2, j - (i + 2)) { try emit(v); i = j; continue }
            }
            out.append(c); i += 1
        }
        if pendingHigh != nil { throw CodecError("The text ends with an unpaired high surrogate.") }
        return String(out)
    }

    // Quoted-printable (RFC 2045)

    public static func qpEncode(_ data: Data) -> String {
        var out = "", lineLen = 0
        func add(_ s: String) {
            if lineLen + s.count > 75 { out += "=\r\n"; lineLen = 0 }
            out += s; lineLen += s.count
        }
        let bytes = [UInt8](data)
        for (i, b) in bytes.enumerated() {
            if b == 0x0A { out += "\r\n"; lineLen = 0; continue }
            if b == 0x0D, i + 1 < bytes.count, bytes[i + 1] == 0x0A { continue }
            let nextIsBreak = i + 1 == bytes.count || bytes[i + 1] == 0x0A || bytes[i + 1] == 0x0D
            if (b == 0x20 || b == 0x09) && !nextIsBreak { add(String(UnicodeScalar(b))); continue }
            if (33...126).contains(b) && b != 0x3D { add(String(UnicodeScalar(b))); continue }
            add(String(format: "=%02X", b))
        }
        return out
    }

    public static func qpDecode(_ text: String) throws -> Data {
        let s = text.replacingOccurrences(of: "=\r\n", with: "").replacingOccurrences(of: "=\n", with: "")
        var out = Data()
        let bytes = Array(s.utf8)
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x3D {
                guard i + 2 < bytes.count, let v = UInt8(String(decoding: bytes[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) else {
                    throw CodecError("“=” must be followed by two hex digits in quoted-printable.")
                }
                out.append(v); i += 3
            } else {
                out.append(bytes[i]); i += 1
            }
        }
        return out
    }

    public static func rot13(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { u -> Unicode.Scalar in
            switch u.value {
            case 65...90: return Unicode.Scalar((u.value - 65 + 13) % 26 + 65)!
            case 97...122: return Unicode.Scalar((u.value - 97 + 13) % 26 + 97)!
            default: return u
            }
        }))
    }
}

// MARK: - HTML entities

public enum HTMLEntities {
    static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "copy": "©", "reg": "®",
        "trade": "™", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "sect": "§", "deg": "°", "plusmn": "±",
        "times": "×", "divide": "÷", "micro": "µ", "para": "¶", "middot": "·", "laquo": "«", "raquo": "»",
        "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "bdquo": "„", "ndash": "–", "mdash": "—",
        "hellip": "…", "bull": "•", "prime": "′", "Prime": "″", "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓",
        "harr": "↔", "le": "≤", "ge": "≥", "ne": "≠", "asymp": "≈", "infin": "∞", "frac12": "½", "frac14": "¼",
        "frac34": "¾", "sup2": "²", "sup3": "³", "iexcl": "¡", "iquest": "¿", "shy": "\u{00AD}", "ensp": "\u{2002}",
        "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwnj": "\u{200C}", "zwj": "\u{200D}", "auml": "ä", "ouml": "ö",
        "uuml": "ü", "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß", "eacute": "é", "egrave": "è", "ecirc": "ê",
        "aacute": "á", "agrave": "à", "acirc": "â", "iacute": "í", "oacute": "ó", "uacute": "ú", "ntilde": "ñ",
        "ccedil": "ç", "Eacute": "É", "aring": "å", "Aring": "Å", "aelig": "æ", "oslash": "ø", "Oslash": "Ø",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "pi": "π", "sigma": "σ", "omega": "ω", "Omega": "Ω",
        "hearts": "♥", "check": "✓", "star": "☆",
    ]

    /// Escapes the five HTML special characters; with `nonASCII`, everything outside ASCII becomes &#x…;.
    public static func encode(_ s: String, nonASCII: Bool = false) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default:
                if nonASCII && !u.isASCII { out += "&#x\(String(u.value, radix: 16, uppercase: true));" }
                else { out.unicodeScalars.append(u) }
            }
        }
        return out
    }

    public static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = s[s.index(after: i)..<semi]
                var replacement: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else if name.hasPrefix("#") {
                    replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else {
                    replacement = named[String(name)]
                }
                if let r = replacement { out += r; i = s.index(after: semi); continue }
            }
            out.append(s[i]); i = s.index(after: i)
        }
        return out
    }
}

// MARK: - Punycode (RFC 3492) and IDNA domains

public enum Punycode {
    static let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700, initialBias = 72, initialN = 128

    static func adapt(_ delta: Int, _ numPoints: Int, _ first: Bool) -> Int {
        var d = first ? delta / damp : delta / 2
        d += d / numPoints
        var k = 0
        while d > ((base - tMin) * tMax) / 2 { d /= base - tMin; k += base }
        return k + (base - tMin + 1) * d / (d + skew)
    }

    static func digit(_ d: Int) -> Character { Character(Unicode.Scalar(UInt8(d < 26 ? d + 97 : d + 22))) }

    public static func encode(_ input: String) throws -> String {
        let scalars = input.unicodeScalars.map { Int($0.value) }
        var output = String(String.UnicodeScalarView(input.unicodeScalars.filter(\.isASCII)))
        let b = output.unicodeScalars.count
        var h = b
        if b > 0 { output.append("-") }
        var n = initialN, delta = 0, bias = initialBias
        while h < scalars.count {
            guard let m = scalars.filter({ $0 >= n }).min() else { break }
            delta += (m - n) * (h + 1)
            n = m
            for c in scalars {
                if c < n { delta += 1 }
                if c == n {
                    var q = delta, k = base
                    while true {
                        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                        if q < t { break }
                        output.append(digit(t + (q - t) % (base - t)))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(digit(q))
                    bias = adapt(delta, h + 1, h == b)
                    delta = 0; h += 1
                }
            }
            delta += 1; n += 1
        }
        return output
    }

    public static func decode(_ input: String) throws -> String {
        var output: [Int] = []
        var rest = Substring(input)
        if let dash = input.lastIndex(of: "-") {
            output = input[..<dash].unicodeScalars.map { Int($0.value) }
            rest = input[input.index(after: dash)...]
        }
        var n = initialN, i = 0, bias = initialBias
        var pending = Array(rest.unicodeScalars)
        while !pending.isEmpty {
            let oldi = i
            var w = 1, k = base
            while true {
                guard !pending.isEmpty else { throw CodecError("This Punycode is cut off.") }
                let c = pending.removeFirst().value
                let d: Int
                switch c {
                case 48...57: d = Int(c) - 22
                case 65...90: d = Int(c) - 65
                case 97...122: d = Int(c) - 97
                default: throw CodecError("“\(Character(Unicode.Scalar(c)!))” isn't a Punycode digit.")
                }
                i += d * w
                let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                if d < t { break }
                w *= base - t
                k += base
            }
            bias = adapt(i - oldi, output.count + 1, oldi == 0)
            n += i / (output.count + 1)
            i %= output.count + 1
            output.insert(n, at: i)
            i += 1
        }
        let scalars = try output.map { v -> Unicode.Scalar in
            guard let u = Unicode.Scalar(UInt32(v)) else { throw CodecError("This Punycode decodes to an invalid character.") }
            return u
        }
        return String(String.UnicodeScalarView(scalars))
    }

    /// "münchen.de" → "xn--mnchen-3ya.de". Keeps a scheme and path if a full URL is pasted.
    public static func encodeDomain(_ s: String) throws -> String {
        try mapHost(s) { label in
            label.unicodeScalars.allSatisfy(\.isASCII) ? label : "xn--" + (try encode(label.lowercased()))
        }
    }

    public static func decodeDomain(_ s: String) throws -> String {
        try mapHost(s) { label in
            label.lowercased().hasPrefix("xn--") ? try decode(String(label.dropFirst(4))) : label
        }
    }

    static func mapHost(_ s: String, _ f: (String) throws -> String) throws -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        var prefix = "", host = trimmed, suffix = ""
        if let r = trimmed.range(of: "://") {
            prefix = String(trimmed[..<r.upperBound])
            host = String(trimmed[r.upperBound...])
        }
        if let slash = host.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" || $0 == ":" }) {
            suffix = String(host[slash...]); host = String(host[..<slash])
        }
        let labels = try host.split(separator: ".", omittingEmptySubsequences: false).map { try f(String($0)) }
        return prefix + labels.joined(separator: ".") + suffix
    }
}

// MARK: - Morse (ITU)

public enum Morse {
    static let table: [Character: String] = [
        "A": ".-", "B": "-...", "C": "-.-.", "D": "-..", "E": ".", "F": "..-.", "G": "--.", "H": "....", "I": "..",
        "J": ".---", "K": "-.-", "L": ".-..", "M": "--", "N": "-.", "O": "---", "P": ".--.", "Q": "--.-", "R": ".-.",
        "S": "...", "T": "-", "U": "..-", "V": "...-", "W": ".--", "X": "-..-", "Y": "-.--", "Z": "--..",
        "0": "-----", "1": ".----", "2": "..---", "3": "...--", "4": "....-", "5": ".....", "6": "-....", "7": "--...",
        "8": "---..", "9": "----.", ".": ".-.-.-", ",": "--..--", "?": "..--..", "'": ".----.", "!": "-.-.--",
        "/": "-..-.", "(": "-.--.", ")": "-.--.-", "&": ".-...", ":": "---...", ";": "-.-.-.", "=": "-...-",
        "+": ".-.-.", "-": "-....-", "_": "..--.-", "\"": ".-..-.", "$": "...-..-", "@": ".--.-.",
        "Ä": ".-.-", "Ö": "---.", "Ü": "..--", "É": "..-..", "Ñ": "--.--",
    ]
    static let reverse: [String: Character] = Dictionary(table.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })

    /// Letters separated by spaces, words by " / ". Characters with no Morse code are dropped.
    public static func encode(_ s: String) -> String {
        s.uppercased().split(whereSeparator: \.isWhitespace).map { word in
            word.compactMap { table[$0] }.joined(separator: " ")
        }.filter { !$0.isEmpty }.joined(separator: " / ")
    }

    public static func decode(_ s: String) throws -> String {
        let normalized = s.replacingOccurrences(of: "·", with: ".").replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "_", with: "-")
        let words = normalized.components(separatedBy: CharacterSet(charactersIn: "/|\n")).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        // Also accept three spaces as a word gap.
        let expanded = words.flatMap { $0.components(separatedBy: "   ") }
        return try expanded.map { word in
            String(try word.split(separator: " ").map { code -> Character in
                guard let c = reverse[String(code)] else { throw CodecError("“\(code)” isn't a Morse letter.") }
                return c
            })
        }.joined(separator: " ")
    }
}
