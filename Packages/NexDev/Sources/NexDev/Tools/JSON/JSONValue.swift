import Foundation

/// A JSON document that keeps key order and the exact text of numbers (so 12345678901234567890 and 0.1
/// survive a round trip unchanged).
public indirect enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([JSONValue])
    case object([(key: String, value: JSONValue)])

    public static func == (a: JSONValue, b: JSONValue) -> Bool {
        switch (a, b) {
        case (.null, .null): return true
        case let (.bool(x), .bool(y)): return x == y
        case let (.number(x), .number(y)): return x == y || (Double(x) != nil && Double(x) == Double(y))
        case let (.string(x), .string(y)): return x == y
        case let (.array(x), .array(y)): return x == y
        case let (.object(x), .object(y)):
            return x.count == y.count && zip(x, y).allSatisfy { $0.key == $1.key && $0.value == $1.value }
        default: return false
        }
    }

    public var typeName: String {
        switch self {
        case .null: "null"
        case .bool: "boolean"
        case .number: "number"
        case .string: "string"
        case .array(let a): "array[\(a.count)]"
        case .object(let o): "object{\(o.count)}"
        }
    }

    public var isContainer: Bool {
        switch self {
        case .array, .object: true
        default: false
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o.first { $0.key == key }?.value }
        return nil
    }

    public var children: [(label: String, value: JSONValue)] {
        switch self {
        case .array(let a): a.enumerated().map { (label: "[\($0.offset)]", value: $0.element) }
        case .object(let o): o.map { (label: $0.key, value: $0.value) }
        default: []
        }
    }

    /// Counts every value in the tree (for the summary line).
    public var nodeCount: Int {
        1 + children.reduce(0) { $0 + $1.value.nodeCount }
    }

    public var depth: Int {
        1 + (children.map(\.value.depth).max() ?? 0)
    }

    /// Same document with object keys sorted (recursively), natural order.
    public func sortedKeys() -> JSONValue {
        switch self {
        case .array(let a): return .array(a.map { $0.sortedKeys() })
        case .object(let o):
            return .object(o.map { (key: $0.key, value: $0.value.sortedKeys()) }
                .sorted { $0.key.compare($1.key, options: [.numeric]) == .orderedAscending })
        default: return self
        }
    }

    // MARK: Foundation bridging (plist, YAML)

    /// Plain Foundation objects: NSNull, Bool, Int/Double, String, [Any], [String: Any].
    public var foundationObject: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n):
            if let i = Int(n) { return i }
            return Double(n) ?? 0
        case .string(let s): return s
        case .array(let a): return a.map(\.foundationObject)
        case .object(let o):
            var d: [String: Any] = [:]
            for (k, v) in o { d[k] = v.foundationObject }
            return d
        }
    }

    public init(foundation object: Any?) {
        guard let obj = object, !(obj is NSNull) else { self = .null; return }
        if !(obj is String), let n = obj as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue); return }
            if CFNumberIsFloatType(n) { self = .number(JSONValue.format(n.doubleValue)); return }
            self = .number(n.stringValue); return
        }
        switch obj {
        case let s as String: self = .string(s)
        case let date as Date: self = .string(ISO8601DateFormatter().string(from: date))
        case let data as Data: self = .string(data.base64EncodedString())
        case let a as [Any]: self = .array(a.map { JSONValue(foundation: $0) })
        case let d as [String: Any]:
            self = .object(d.keys.sorted().map { (key: $0, value: JSONValue(foundation: d[$0])) })
        case let d as [AnyHashable: Any]:
            var pairs: [(key: String, value: JSONValue)] = d.map { (key: "\($0.key)", value: JSONValue(foundation: $0.value)) }
            pairs.sort { $0.key < $1.key }
            self = .object(pairs)
        default: self = .string("\(obj)")
        }
    }

    static func format(_ d: Double) -> String {
        if d.isNaN || d.isInfinite { return "null" }
        if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return "\(d)"
    }
}

// MARK: - Parser

public struct JSONParseError: LocalizedError, Equatable, Sendable {
    public let message: String
    public let line: Int
    public let column: Int
    public let offset: Int
    public var errorDescription: String? { "Line \(line), column \(column): \(message)" }
}

public struct JSONParseResult: Sendable {
    public let value: JSONValue
    /// Keys that appear twice in the same object ("key (line n)").
    public let duplicateKeys: [String]
    /// True when JSON5 or comment features were needed.
    public let usedExtensions: Bool
}

/// A byte-level JSON parser with exact error positions. With `lenient`, it also accepts JSON5 and
/// JSON-with-comments: // and /* */ comments, trailing commas, single-quoted strings, unquoted keys,
/// hex numbers, leading + and ., Infinity and NaN (written back as null).
public struct JSONParser {
    private let bytes: [UInt8]
    private var i = 0
    private let lenient: Bool
    private var duplicates: [String] = []
    private var usedExtensions = false
    private var depth = 0
    static let maxDepth = 200   // deep recursion overflows the 512 KB stack of background threads

    public static func parse(_ text: String, lenient: Bool = true) throws -> JSONParseResult {
        var p = JSONParser(bytes: Array(text.utf8), lenient: lenient)
        return try p.parseDocument()
    }

    init(bytes: [UInt8], lenient: Bool) {
        self.bytes = bytes; self.lenient = lenient
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3 }
    }

    private mutating func parseDocument() throws -> JSONParseResult {
        skipSpace()
        if i >= bytes.count { throw error("The document is empty.") }
        let v = try parseValue()
        skipSpace()
        if i < bytes.count { throw error("Unexpected “\(currentChar)” after the end of the document.") }
        return JSONParseResult(value: v, duplicateKeys: duplicates, usedExtensions: usedExtensions)
    }

    private var currentChar: String {
        guard i < bytes.count else { return "end of text" }
        var j = i + 1
        while j < bytes.count, bytes[j] & 0xC0 == 0x80 { j += 1 }
        return String(decoding: bytes[i..<j], as: UTF8.self)
    }

    private func error(_ message: String, at pos: Int? = nil) -> JSONParseError {
        let p = min(pos ?? i, bytes.count)
        var line = 1, col = 1
        var k = 0
        while k < p {
            if bytes[k] == 0x0A { line += 1; col = 1 } else if bytes[k] & 0xC0 != 0x80 { col += 1 }
            k += 1
        }
        return JSONParseError(message: message, line: line, column: col, offset: p)
    }

    private mutating func skipSpace() {
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 { i += 1; continue }
            if lenient, b == 0x2F, i + 1 < bytes.count {
                if bytes[i + 1] == 0x2F {
                    usedExtensions = true
                    while i < bytes.count, bytes[i] != 0x0A { i += 1 }
                    continue
                }
                if bytes[i + 1] == 0x2A {
                    usedExtensions = true
                    i += 2
                    while i + 1 < bytes.count, !(bytes[i] == 0x2A && bytes[i + 1] == 0x2F) { i += 1 }
                    i = min(i + 2, bytes.count)
                    continue
                }
            }
            if lenient, b == 0xC2, i + 1 < bytes.count, bytes[i + 1] == 0xA0 { i += 2; continue }
            break
        }
    }

    private mutating func parseValue() throws -> JSONValue {
        guard i < bytes.count else { throw error("The document ends where a value was expected.") }
        let b = bytes[i]
        if b == UInt8(ascii: "{") { return try parseObject() }
        if b == UInt8(ascii: "[") { return try parseArray() }
        if b == 0x22 { return .string(try parseString(quote: 0x22)) }
        if b == 0x27 && lenient { usedExtensions = true; return .string(try parseString(quote: 0x27)) }
        if b == UInt8(ascii: "t") { try literal("true"); return .bool(true) }
        if b == UInt8(ascii: "f") { try literal("false"); return .bool(false) }
        if b == UInt8(ascii: "n") { try literal("null"); return .null }
        if b == UInt8(ascii: "N") && lenient { try literal("NaN"); usedExtensions = true; return .null }
        if b == UInt8(ascii: "I") && lenient { try literal("Infinity"); usedExtensions = true; return .null }
        return try parseNumber()
    }

    private mutating func literal(_ word: String) throws {
        let w = Array(word.utf8)
        guard i + w.count <= bytes.count, Array(bytes[i..<i + w.count]) == w else {
            throw error("Unexpected “\(currentChar)”. Expected a value (string, number, object, array, true, false or null).")
        }
        i += w.count
    }

    private mutating func enter() throws {
        depth += 1
        if depth > Self.maxDepth { throw error("Nesting is deeper than \(Self.maxDepth) levels.") }
    }

    private mutating func parseObject() throws -> JSONValue {
        try enter(); defer { depth -= 1 }
        let start = i
        i += 1
        var members: [(key: String, value: JSONValue)] = []
        var seen = Set<String>()
        skipSpace()
        if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object([]) }
        while true {
            skipSpace()
            guard i < bytes.count else { throw error("The object that starts here is never closed with }.", at: start) }
            if lenient, bytes[i] == UInt8(ascii: "}"), !members.isEmpty { usedExtensions = true; i += 1; break }
            let key: String
            if bytes[i] == 0x22 { key = try parseString(quote: 0x22) }
            else if lenient, bytes[i] == 0x27 { usedExtensions = true; key = try parseString(quote: 0x27) }
            else if lenient, isIdentStart(bytes[i]) {
                usedExtensions = true
                let s = i
                while i < bytes.count, isIdentPart(bytes[i]) { i += 1 }
                key = String(decoding: bytes[s..<i], as: UTF8.self)
            } else { throw error("Expected a key in double quotes, found “\(currentChar)”.") }
            skipSpace()
            guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw error("Expected “:” after the key \"\(key)\".") }
            i += 1
            skipSpace()
            let keyLine = seen.contains(key) ? error("", at: i).line : 0
            let value = try parseValue()
            if !seen.insert(key).inserted { duplicates.append("\(key) (line \(keyLine))") }
            members.append((key: key, value: value))
            skipSpace()
            guard i < bytes.count else { throw error("The object that starts here is never closed with }.", at: start) }
            if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
            if bytes[i] == UInt8(ascii: "}") { i += 1; break }
            throw error("Expected “,” or “}” after a value in an object, found “\(currentChar)”.")
        }
        return .object(members)
    }

    private mutating func parseArray() throws -> JSONValue {
        try enter(); defer { depth -= 1 }
        let start = i
        i += 1
        var items: [JSONValue] = []
        skipSpace()
        if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array([]) }
        while true {
            skipSpace()
            guard i < bytes.count else { throw error("The array that starts here is never closed with ].", at: start) }
            if lenient, bytes[i] == UInt8(ascii: "]"), !items.isEmpty { usedExtensions = true; i += 1; break }
            items.append(try parseValue())
            skipSpace()
            guard i < bytes.count else { throw error("The array that starts here is never closed with ].", at: start) }
            if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
            if bytes[i] == UInt8(ascii: "]") { i += 1; break }
            throw error("Expected “,” or “]” after an array item, found “\(currentChar)”.")
        }
        return .array(items)
    }

    private func isIdentStart(_ b: UInt8) -> Bool {
        (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 0x5F || b == 0x24 || b >= 0x80
    }
    private func isIdentPart(_ b: UInt8) -> Bool { isIdentStart(b) || (b >= 48 && b <= 57) }

    private mutating func parseString(quote: UInt8) throws -> String {
        let start = i
        i += 1
        var out = [UInt8]()
        while true {
            guard i < bytes.count else { throw error("This string is never closed.", at: start) }
            let b = bytes[i]
            if b == quote { i += 1; break }
            if b == 0x5C {
                i += 1
                guard i < bytes.count else { throw error("This string is never closed.", at: start) }
                let e = bytes[i]
                switch e {
                case 0x22, 0x5C, 0x2F, 0x27: out.append(e)
                case 0x62: out.append(0x08)
                case 0x66: out.append(0x0C)
                case 0x6E: out.append(0x0A)
                case 0x72: out.append(0x0D)
                case 0x74: out.append(0x09)
                case 0x0A where lenient: break
                case 0x75:
                    var v = try hex4(at: i + 1)
                    i += 4
                    if (0xD800...0xDBFF).contains(v), i + 6 < bytes.count, bytes[i + 1] == 0x5C, bytes[i + 2] == 0x75 {
                        let low = try hex4(at: i + 3)
                        if (0xDC00...0xDFFF).contains(low) {
                            v = 0x10000 + ((v - 0xD800) << 10) + (low - 0xDC00)
                            i += 6
                        }
                    }
                    let scalar = Unicode.Scalar(v) ?? "\u{FFFD}"
                    out.append(contentsOf: Array(String(Character(scalar)).utf8))
                default:
                    throw error("“\\\(String(decoding: [e], as: UTF8.self))” isn't a valid escape in a string.")
                }
                i += 1
                continue
            }
            if b < 0x20 {
                if lenient { out.append(b); i += 1; continue }
                throw error("Control characters (like a raw line break or tab) must be escaped inside strings.")
            }
            out.append(b)
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    private func hex4(at p: Int) throws -> UInt32 {
        guard p + 4 <= bytes.count, let v = UInt32(String(decoding: bytes[p..<p + 4], as: UTF8.self), radix: 16) else {
            throw error("\\u must be followed by four hex digits.", at: p)
        }
        return v
    }

    private static func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }

    private mutating func parseNumber() throws -> JSONValue {
        let start = i
        if lenient, i + 1 < bytes.count, bytes[i] == 0x30, bytes[i + 1] | 0x20 == 0x78 {
            usedExtensions = true
            i += 2
            let s = i
            while i < bytes.count, Self.isDigit(bytes[i]) || ((bytes[i] | 0x20) >= 97 && (bytes[i] | 0x20) <= 102) { i += 1 }
            guard let v = UInt64(String(decoding: bytes[s..<i], as: UTF8.self), radix: 16) else { throw error("Invalid hex number.", at: start) }
            return .number(String(v))
        }
        if i < bytes.count, bytes[i] == 0x2D || (lenient && bytes[i] == 0x2B) {
            if bytes[i] == 0x2B { usedExtensions = true }
            i += 1
            if lenient, i < bytes.count, bytes[i] == UInt8(ascii: "I") { try literal("Infinity"); return .null }
        }
        let intStart = i
        while i < bytes.count, Self.isDigit(bytes[i]) { i += 1 }
        if i == intStart && !(lenient && i < bytes.count && bytes[i] == 0x2E) {
            i = start
            throw error("Unexpected “\(currentChar)”. Expected a value (string, number, object, array, true, false or null).")
        }
        if !lenient, i - intStart > 1, bytes[intStart] == 0x30 {
            throw error("Numbers can't have leading zeros.", at: intStart)
        }
        if i < bytes.count, bytes[i] == 0x2E {
            i += 1
            let f = i
            while i < bytes.count, Self.isDigit(bytes[i]) { i += 1 }
            if i == f && !lenient { throw error("A decimal point must be followed by digits.") }
        }
        if i < bytes.count, bytes[i] | 0x20 == 0x65 {
            i += 1
            if i < bytes.count, bytes[i] == 0x2B || bytes[i] == 0x2D { i += 1 }
            let e = i
            while i < bytes.count, Self.isDigit(bytes[i]) { i += 1 }
            if i == e { throw error("An exponent must have digits.") }
        }
        var text = String(decoding: bytes[start..<i], as: UTF8.self)
        if text.hasPrefix("+") { text.removeFirst() }
        if text.hasPrefix(".") { text = "0" + text }
        if text.hasPrefix("-.") { text = "-0" + text.dropFirst() }
        if text.hasSuffix(".") { text.removeLast() }
        return .number(text)
    }
}

// MARK: - Writer

public enum JSONIndent: String, Codable, CaseIterable, Sendable, Identifiable {
    case two, four, tab, minified
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .two: "2 spaces"
        case .four: "4 spaces"
        case .tab: "Tabs"
        case .minified: "Minified"
        }
    }
    var unit: String {
        switch self {
        case .two: "  "
        case .four: "    "
        case .tab: "\t"
        case .minified: ""
        }
    }
}

public enum JSONWriter {
    public static func write(_ v: JSONValue, indent: JSONIndent = .two, escapeNonASCII: Bool = false) -> String {
        var out = ""
        out.reserveCapacity(1024)
        emit(v, indent: indent, level: 0, escapeNonASCII: escapeNonASCII, into: &out)
        return out
    }

    static func emit(_ v: JSONValue, indent: JSONIndent, level: Int, escapeNonASCII: Bool, into out: inout String) {
        let pretty = indent != .minified
        switch v {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let n): out += n
        case .string(let s): out += quote(s, escapeNonASCII: escapeNonASCII)
        case .array(let a):
            if a.isEmpty { out += "[]"; return }
            out += "["
            for (idx, item) in a.enumerated() {
                if idx > 0 { out += "," }
                if pretty { out += "\n" + String(repeating: indent.unit, count: level + 1) }
                emit(item, indent: indent, level: level + 1, escapeNonASCII: escapeNonASCII, into: &out)
            }
            if pretty { out += "\n" + String(repeating: indent.unit, count: level) }
            out += "]"
        case .object(let o):
            if o.isEmpty { out += "{}"; return }
            out += "{"
            for (idx, m) in o.enumerated() {
                if idx > 0 { out += "," }
                if pretty { out += "\n" + String(repeating: indent.unit, count: level + 1) }
                out += quote(m.key, escapeNonASCII: escapeNonASCII)
                out += pretty ? ": " : ":"
                emit(m.value, indent: indent, level: level + 1, escapeNonASCII: escapeNonASCII, into: &out)
            }
            if pretty { out += "\n" + String(repeating: indent.unit, count: level) }
            out += "}"
        }
    }

    public static func quote(_ s: String, escapeNonASCII: Bool = false) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            default:
                if u.value < 0x20 || (escapeNonASCII && !u.isASCII) {
                    for unit in String(u).utf16 { out += String(format: "\\u%04x", unit) }
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }
}
