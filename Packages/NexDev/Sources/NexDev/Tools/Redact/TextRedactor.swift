import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

public enum SensitiveKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case email, phone, iban, card, name, address, url, ip, date
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .email: "Emails"
        case .phone: "Phone numbers"
        case .iban: "IBANs"
        case .card: "Card numbers"
        case .name: "Names"
        case .address: "Addresses"
        case .url: "Links"
        case .ip: "IP addresses"
        case .date: "Dates"
        }
    }
    public var label: String {
        switch self {
        case .email: "[EMAIL]"
        case .phone: "[PHONE]"
        case .iban: "[IBAN]"
        case .card: "[CARD]"
        case .name: "[NAME]"
        case .address: "[ADDRESS]"
        case .url: "[LINK]"
        case .ip: "[IP]"
        case .date: "[DATE]"
        }
    }
}

public enum MaskStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case blocks, stars, label, keepLast4
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .blocks: "Blocks ████"
        case .stars: "Stars ****"
        case .label: "Labels [EMAIL]"
        case .keepLast4: "Keep last 4 ****1234"
        }
    }
}

public struct SensitiveMatch: Sendable, Equatable, Identifiable {
    public var id: String { "\(range.location):\(range.length)" }
    public let kind: SensitiveKind
    public let range: NSRange
    public let text: String
}

public enum TextRedactor {
    public static let defaultKinds: Set<SensitiveKind> = [.email, .phone, .iban, .card, .name, .address]

    public static func find(in text: String, kinds: Set<SensitiveKind>) -> [SensitiveMatch] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var found: [SensitiveMatch] = []
        func add(_ kind: SensitiveKind, _ r: NSRange) {
            guard r.length > 0, !found.contains(where: { NSIntersectionRange($0.range, r).length > 0 }) else { return }
            found.append(SensitiveMatch(kind: kind, range: r, text: ns.substring(with: r)))
        }
        func regex(_ p: String, _ kind: SensitiveKind, check: ((String) -> Bool)? = nil) {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { return }
            for m in re.matches(in: text, range: full) {
                let s = ns.substring(with: m.range)
                if check?(s) ?? true { add(kind, m.range) }
            }
        }
        // Most specific first so overlapping finds keep the right label.
        if kinds.contains(.email) { regex("[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}", .email) }
        if kinds.contains(.iban) { regex("\\b[A-Z]{2}\\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,4})?\\b", .iban, check: validIBAN) }
        if kinds.contains(.card) { regex("\\b(?:\\d[ -]?){12,18}\\d\\b", .card, check: luhn) }
        if kinds.contains(.ip) {
            regex("\\b(?:(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)\\.){3}(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)\\b", .ip)
            regex("\\b(?:[0-9a-f]{1,4}:){2,7}[0-9a-f]{1,4}\\b", .ip)
        }
        var types: NSTextCheckingResult.CheckingType = []
        if kinds.contains(.phone) { types.insert(.phoneNumber) }
        if kinds.contains(.address) { types.insert(.address) }
        if kinds.contains(.url) { types.insert(.link) }
        if kinds.contains(.date) { types.insert(.date) }
        if !types.isEmpty, let detector = try? NSDataDetector(types: types.rawValue) {
            for m in detector.matches(in: text, range: full) {
                switch m.resultType {
                case .phoneNumber: add(.phone, m.range)
                case .address: add(.address, m.range)
                case .link:
                    if m.url?.scheme == "mailto" { if kinds.contains(.email) { add(.email, m.range) } } else { add(.url, m.range) }
                case .date: add(.date, m.range)
                default: break
                }
            }
        }
        #if canImport(NaturalLanguage)
        if kinds.contains(.name) {
            let tagger = NLTagger(tagSchemes: [.nameType])
            tagger.string = text
            tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                                 options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
                if tag == .personalName { add(.name, NSRange(range, in: text)) }
                return true
            }
        }
        #endif
        return found.sorted { $0.range.location < $1.range.location }
    }

    public static func redact(_ text: String, matches: [SensitiveMatch], style: MaskStyle, symbol: Character = "█") -> String {
        let ns = NSMutableString(string: text)
        for m in matches.sorted(by: { $0.range.location > $1.range.location }) {
            ns.replaceCharacters(in: m.range, with: mask(m, style: style, symbol: symbol))
        }
        return ns as String
    }

    static func mask(_ m: SensitiveMatch, style: MaskStyle, symbol: Character) -> String {
        switch style {
        case .label: return m.kind.label
        case .blocks: return String(repeating: symbol, count: max(3, m.text.count))
        case .stars: return String(repeating: "*", count: max(3, m.text.count))
        case .keepLast4:
            let alnum = m.text.filter { $0.isLetter || $0.isNumber }
            guard alnum.count > 6 else { return String(repeating: "*", count: m.text.count) }
            var keep = 4
            return String(m.text.reversed().map { c -> Character in
                guard c.isLetter || c.isNumber else { return c }
                if keep > 0 { keep -= 1; return c }
                return "*"
            }.reversed())
        }
    }

    public static func luhn(_ s: String) -> Bool {
        let digits = s.compactMap { $0.wholeNumberValue }
        guard (13...19).contains(digits.count) else { return false }
        var sum = 0
        for (i, d) in digits.reversed().enumerated() {
            if i % 2 == 1 { let x = d * 2; sum += x > 9 ? x - 9 : x } else { sum += d }
        }
        return sum % 10 == 0
    }

    /// ISO 13616 mod-97 check.
    public static func validIBAN(_ s: String) -> Bool {
        let c = s.uppercased().filter { !$0.isWhitespace }
        guard (15...34).contains(c.count) else { return false }
        let rearranged = c.dropFirst(4) + c.prefix(4)
        var rem = 0
        for ch in rearranged {
            if let d = ch.wholeNumberValue { rem = (rem * 10 + d) % 97 }
            else if let a = ch.asciiValue, ch.isLetter { rem = (rem * 100 + Int(a) - 55) % 97 }
            else { return false }
        }
        return rem == 1
    }
}
