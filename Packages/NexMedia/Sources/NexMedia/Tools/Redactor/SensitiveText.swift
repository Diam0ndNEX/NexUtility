import Foundation

/// What the redactor can find.
public enum RedactionKind: String, CaseIterable, Codable, Sendable, Identifiable, Hashable {
    case face, person, email, phone, address, card, iban, date, link, barcode, allText, manual
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .face: "Faces"
        case .person: "People"
        case .email: "Emails"
        case .phone: "Phone numbers"
        case .address: "Addresses"
        case .card: "Card numbers"
        case .iban: "IBANs"
        case .date: "Dates"
        case .link: "Links"
        case .barcode: "QR codes and barcodes"
        case .allText: "All text"
        case .manual: "Manual"
        }
    }

    public var symbol: String {
        switch self {
        case .face: "face.dashed"
        case .person: "figure.stand"
        case .email: "at"
        case .phone: "phone"
        case .address: "house"
        case .card: "creditcard"
        case .iban: "building.columns"
        case .date: "calendar"
        case .link: "link"
        case .barcode: "qrcode"
        case .allText: "text.alignleft"
        case .manual: "hand.draw"
        }
    }

    /// Found in recognised text.
    public var isText: Bool { [.email, .phone, .address, .card, .iban, .date, .link, .allText].contains(self) }
    /// Kinds that are picked by a detector (manual is drawn by hand).
    public static var detectable: [RedactionKind] { allCases.filter { $0 != .manual } }
}

/// Finds sensitive items in a line of text. Pure Swift, used on Vision's recognised text.
public enum SensitiveText {
    public struct Match: Equatable, Sendable {
        public let range: Range<String.Index>
        public let kind: RedactionKind
    }

    static let emailRegex = try! NSRegularExpression(pattern: #"[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#, options: [.caseInsensitive])
    static let cardRegex = try! NSRegularExpression(pattern: #"(?<![\d])(?:\d[ \-]?){12,18}\d(?![\d])"#)
    static let ibanRegex = try! NSRegularExpression(pattern: #"\b[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]){11,30}\b"#)
    static let phoneRegex = try! NSRegularExpression(pattern: #"(?<![\w])\+?\(?\d[\d ()\-/.]{6,}\d(?![\w])"#)

    public static func find(in text: String, kinds: Set<RedactionKind>) -> [Match] {
        var out: [Match] = []
        let ns = NSRange(text.startIndex..., in: text)
        func regex(_ re: NSRegularExpression, _ kind: RedactionKind, _ check: (String) -> Bool = { _ in true }) {
            for m in re.matches(in: text, range: ns) {
                guard let r = Range(m.range, in: text), check(String(text[r])) else { continue }
                out.append(Match(range: r, kind: kind))
            }
        }
        if kinds.contains(.card) { regex(cardRegex, .card) { luhn($0) } }
        if kinds.contains(.iban) {
            // The pattern can run into following words; try shorter prefixes until the checksum fits.
            for m in ibanRegex.matches(in: text, range: ns) {
                guard let r = Range(m.range, in: text) else { continue }
                var end = r.upperBound
                while text.distance(from: r.lowerBound, to: end) >= 15 {
                    if ibanValid(String(text[r.lowerBound..<end])) { out.append(Match(range: r.lowerBound..<end, kind: .iban)); break }
                    guard let space = text[r.lowerBound..<end].lastIndex(of: " ") else { break }
                    end = space
                }
            }
        }
        if kinds.contains(.email) { regex(emailRegex, .email) }
        var types: NSTextCheckingResult.CheckingType = []
        if kinds.contains(.phone) { types.insert(.phoneNumber) }
        if kinds.contains(.address) { types.insert(.address) }
        if kinds.contains(.date) { types.insert(.date) }
        if kinds.contains(.link) { types.insert(.link) }
        if !types.isEmpty, let detector = try? NSDataDetector(types: types.rawValue) {
            for m in detector.matches(in: text, range: ns) {
                guard let r = Range(m.range, in: text) else { continue }
                switch m.resultType {
                case .phoneNumber: out.append(Match(range: r, kind: .phone))
                case .address: out.append(Match(range: r, kind: .address))
                case .date: out.append(Match(range: r, kind: .date))
                case .link:
                    // Emails come back as mailto: links; they're found by the email pattern.
                    if m.url?.scheme?.lowercased() != "mailto" { out.append(Match(range: r, kind: .link)) }
                default: break
                }
            }
        }
        // Phone numbers the detector misses (international formats without context).
        if kinds.contains(.phone) {
            regex(phoneRegex, .phone) { s in
                let digits = s.filter(\.isNumber).count
                return digits >= 7 && digits <= 15 && !luhn(s)
            }
        }
        if kinds.contains(.allText), !text.trimmingCharacters(in: .whitespaces).isEmpty {
            out.append(Match(range: text.startIndex..<text.endIndex, kind: .allText))
        }
        return dedupe(out)
    }

    /// Stronger kinds win where matches overlap (a card number is not also a phone number).
    static func dedupe(_ matches: [Match]) -> [Match] {
        let rank: [RedactionKind: Int] = [.card: 0, .iban: 1, .email: 2, .link: 3, .address: 4, .phone: 5, .date: 6, .allText: 7]
        var kept: [Match] = []
        for m in matches.sorted(by: { (rank[$0.kind] ?? 9) < (rank[$1.kind] ?? 9) }) {
            if m.kind == .allText || !kept.contains(where: { $0.kind != .allText && $0.range.overlaps(m.range) }) { kept.append(m) }
        }
        return kept.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Luhn checksum over the digits (13–19 digits, like payment cards).
    public static func luhn(_ s: String) -> Bool {
        let digits = s.compactMap(\.wholeNumberValue)
        guard (13...19).contains(digits.count) else { return false }
        var sum = 0
        for (i, d) in digits.reversed().enumerated() {
            if i % 2 == 1 { let x = d * 2; sum += x > 9 ? x - 9 : x } else { sum += d }
        }
        return sum % 10 == 0
    }

    /// IBAN check digits (ISO 13616, mod 97 == 1).
    public static func ibanValid(_ s: String) -> Bool {
        let iban = s.replacingOccurrences(of: " ", with: "").uppercased()
        guard (15...34).contains(iban.count), iban.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        let rearranged = iban.dropFirst(4) + iban.prefix(4)
        var remainder = 0
        for ch in rearranged {
            let value: Int
            if let d = ch.wholeNumberValue { value = d } else { value = Int(ch.asciiValue! - 55) }
            remainder = value >= 10 ? (remainder * 100 + value) % 97 : (remainder * 10 + value) % 97
        }
        return remainder == 1
    }
}
