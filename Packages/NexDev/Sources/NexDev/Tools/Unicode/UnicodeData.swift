import Foundation

public struct UnicodeBlock: Hashable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let range: ClosedRange<UInt32>

    public static let common: [UnicodeBlock] = [
        .init(name: "ASCII", range: 0x00...0x7F),
        .init(name: "Latin-1 Supplement", range: 0x80...0xFF),
        .init(name: "Latin Extended-A", range: 0x100...0x17F),
        .init(name: "Latin Extended-B", range: 0x180...0x24F),
        .init(name: "IPA Extensions", range: 0x250...0x2AF),
        .init(name: "Combining Diacritical Marks", range: 0x300...0x36F),
        .init(name: "Greek and Coptic", range: 0x370...0x3FF),
        .init(name: "Cyrillic", range: 0x400...0x4FF),
        .init(name: "Hebrew", range: 0x590...0x5FF),
        .init(name: "Arabic", range: 0x600...0x6FF),
        .init(name: "Devanagari", range: 0x900...0x97F),
        .init(name: "Thai", range: 0xE00...0xE7F),
        .init(name: "General Punctuation", range: 0x2000...0x206F),
        .init(name: "Superscripts and Subscripts", range: 0x2070...0x209F),
        .init(name: "Currency Symbols", range: 0x20A0...0x20CF),
        .init(name: "Letterlike Symbols", range: 0x2100...0x214F),
        .init(name: "Number Forms", range: 0x2150...0x218F),
        .init(name: "Arrows", range: 0x2190...0x21FF),
        .init(name: "Mathematical Operators", range: 0x2200...0x22FF),
        .init(name: "Miscellaneous Technical", range: 0x2300...0x23FF),
        .init(name: "Enclosed Alphanumerics", range: 0x2460...0x24FF),
        .init(name: "Box Drawing", range: 0x2500...0x257F),
        .init(name: "Block Elements", range: 0x2580...0x259F),
        .init(name: "Geometric Shapes", range: 0x25A0...0x25FF),
        .init(name: "Miscellaneous Symbols", range: 0x2600...0x26FF),
        .init(name: "Dingbats", range: 0x2700...0x27BF),
        .init(name: "Braille Patterns", range: 0x2800...0x28FF),
        .init(name: "CJK Symbols and Punctuation", range: 0x3000...0x303F),
        .init(name: "Hiragana", range: 0x3040...0x309F),
        .init(name: "Katakana", range: 0x30A0...0x30FF),
        .init(name: "Hangul Jamo", range: 0x1100...0x11FF),
        .init(name: "Specials", range: 0xFFF0...0xFFFF),
        .init(name: "Mathematical Alphanumeric Symbols", range: 0x1D400...0x1D7FF),
        .init(name: "Emoticons", range: 0x1F600...0x1F64F),
        .init(name: "Miscellaneous Symbols and Pictographs", range: 0x1F300...0x1F5FF),
        .init(name: "Transport and Map Symbols", range: 0x1F680...0x1F6FF),
        .init(name: "Supplemental Symbols and Pictographs", range: 0x1F900...0x1F9FF),
        .init(name: "Symbols and Pictographs Extended-A", range: 0x1FA70...0x1FAFF),
    ]

    public var scalars: [Unicode.Scalar] { range.compactMap(Unicode.Scalar.init) }
}

public struct ScalarInfo: Sendable, Identifiable, Equatable {
    public var id: UInt32 { scalar.value }
    public let scalar: Unicode.Scalar

    public var codePoint: String { String(format: "U+%04X", scalar.value) }
    public var name: String {
        if let n = scalar.properties.name { return n }
        if let n = scalar.properties.nameAlias { return n }
        if scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) { return ScalarInfo.controlNames[scalar.value] ?? "CONTROL" }
        return "UNNAMED"
    }
    public var display: String {
        if scalar.value < 0x20 { return String(Character(Unicode.Scalar(scalar.value + 0x2400)!)) } // control pictures
        if scalar.value == 0x7F { return "␡" }
        if scalar.properties.generalCategory == .nonspacingMark { return "◌" + String(scalar) }
        return String(scalar)
    }
    public var category: String {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter: "Uppercase letter"
        case .lowercaseLetter: "Lowercase letter"
        case .titlecaseLetter: "Titlecase letter"
        case .modifierLetter: "Modifier letter"
        case .otherLetter: "Letter"
        case .nonspacingMark, .spacingMark, .enclosingMark: "Combining mark"
        case .decimalNumber: "Digit"
        case .letterNumber, .otherNumber: "Number"
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation: "Punctuation"
        case .mathSymbol: "Math symbol"
        case .currencySymbol: "Currency symbol"
        case .modifierSymbol: "Modifier symbol"
        case .otherSymbol: "Symbol"
        case .spaceSeparator: "Space"
        case .lineSeparator, .paragraphSeparator: "Line break"
        case .control: "Control character"
        case .format: "Invisible format character"
        case .surrogate: "Surrogate"
        case .privateUse: "Private use"
        case .unassigned: "Unassigned"
        @unknown default: "Other"
        }
    }
    public var utf8: String { String(scalar).utf8.map { String(format: "%02X", $0) }.joined(separator: " ") }
    public var utf16: String { String(scalar).utf16.map { String(format: "%04X", $0) }.joined(separator: " ") }
    public var htmlEntity: String { String(format: "&#x%X;", scalar.value) }
    public var swiftEscape: String { String(format: "\\u{%X}", scalar.value) }
    public var jsEscape: String {
        scalar.value > 0xFFFF ? String(format: "\\u{%X}", scalar.value) : String(format: "\\u%04X", scalar.value)
    }
    public var cssEscape: String { String(format: "\\%X", scalar.value) }

    static let controlNames: [UInt32: String] = [
        0x00: "NULL", 0x07: "BELL", 0x08: "BACKSPACE", 0x09: "CHARACTER TABULATION", 0x0A: "LINE FEED (LF)",
        0x0B: "LINE TABULATION", 0x0C: "FORM FEED (FF)", 0x0D: "CARRIAGE RETURN (CR)", 0x1B: "ESCAPE", 0x7F: "DELETE",
        0x85: "NEXT LINE (NEL)",
    ]
}

public enum UnicodeSearch {
    /// Finds characters by name words ("arrow right"), "U+2192", hex, or the character itself.
    public static func search(_ query: String, limit: Int = 300) -> [ScalarInfo] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var out: [ScalarInfo] = []
        let upper = q.uppercased()
        var hex = upper
        if hex.hasPrefix("U+") { hex = String(hex.dropFirst(2)) } else if hex.hasPrefix("0X") { hex = String(hex.dropFirst(2)) }
        if hex.count <= 6, let v = UInt32(hex, radix: 16), let s = Unicode.Scalar(v) { out.append(ScalarInfo(scalar: s)) }
        if q.unicodeScalars.count <= 3, q.count == 1 { for s in q.unicodeScalars where !out.contains(where: { $0.scalar == s }) { out.append(ScalarInfo(scalar: s)) } }
        let words = upper.split(separator: " ").map(String.init)
        guard words.allSatisfy({ $0.count >= 2 }) else { return out }
        let ranges: [ClosedRange<UInt32>] = [0x20...0x2FFF, 0x3000...0x33FF, 0xFB00...0xFFFF, 0x1D400...0x1D7FF, 0x1F000...0x1FAFF]
        for r in ranges {
            for v in r {
                guard let s = Unicode.Scalar(v), let name = s.properties.name else { continue }
                if words.allSatisfy({ name.contains($0) }) {
                    if !out.contains(where: { $0.scalar == s }) { out.append(ScalarInfo(scalar: s)) }
                    if out.count >= limit { return out }
                }
            }
        }
        return out
    }
}
