import Foundation

/// Page range text such as "1-3, 7, 10-end", "odd", "even", "all", "-5" or "8-".
/// Pages are 1-based in the text; `groups` returns 0-based indices.
public enum PageRanges {
    /// Each comma-separated part becomes one group (split by ranges makes one file per group).
    public static func groups(_ text: String, pageCount: Int) throws -> [[Int]] {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { throw DocsError.badRange("Type the pages, for example 1-3, 7, 10-end.") }
        guard pageCount > 0 else { throw DocsError.badRange("The document has no pages.") }
        return try parts.map { try group($0, pageCount: pageCount) }
    }

    /// All pages of the text in the order typed (duplicates kept once, first place wins).
    public static func pages(_ text: String, pageCount: Int) throws -> [Int] {
        var seen = Set<Int>()
        return try groups(text, pageCount: pageCount).flatMap { $0 }.filter { seen.insert($0).inserted }
    }

    private static func group(_ part: String, pageCount: Int) throws -> [Int] {
        let p = part.lowercased().replacingOccurrences(of: " ", with: "")
        switch p {
        case "all", "*": return Array(0..<pageCount)
        case "odd": return stride(from: 0, to: pageCount, by: 2).map { $0 }
        case "even": return stride(from: 1, to: pageCount, by: 2).map { $0 }
        default: break
        }
        // Allow "–" and "—" as dashes, and "to".
        let normalized = p.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "to", with: "-")
        if let dash = normalized.firstIndex(of: "-") {
            let a = String(normalized[..<dash]), b = String(normalized[normalized.index(after: dash)...])
            let start = a.isEmpty ? 1 : try number(a, pageCount: pageCount, part: part)
            let end = b.isEmpty ? pageCount : try number(b, pageCount: pageCount, part: part)
            if start <= end { return Array((start - 1)...(end - 1)) }
            return Array(stride(from: start - 1, through: end - 1, by: -1)) // "5-1" = reversed
        }
        return [try number(normalized, pageCount: pageCount, part: part) - 1]
    }

    private static func number(_ s: String, pageCount: Int, part: String) throws -> Int {
        if s == "end" || s == "last" || s == "z" { return pageCount }
        guard let n = Int(s) else { throw DocsError.badRange("\"\(part)\" is not a page range. Use numbers like 1-3, 7, 10-end.") }
        guard n >= 1, n <= pageCount else {
            throw DocsError.badRange("Page \(n) doesn't exist: the document has \(pageCount) page\(pageCount == 1 ? "" : "s").")
        }
        return n
    }

    /// Compact text for 0-based indices: [0,1,2,6] → "1-3, 7".
    public static func describe(_ indices: [Int]) -> String {
        var parts: [String] = []
        var i = 0
        let s = indices
        while i < s.count {
            var j = i
            while j + 1 < s.count, s[j + 1] == s[j] + 1 { j += 1 }
            parts.append(i == j ? "\(s[i] + 1)" : "\(s[i] + 1)-\(s[j] + 1)")
            i = j + 1
        }
        return parts.joined(separator: ", ")
    }
}

/// File names from templates: {name} {n} {count} {start} {end} {date} {page}.
public enum NameTemplate {
    public static func render(_ template: String, name: String, index: Int = 1, count: Int = 1,
                              start: Int? = nil, end: Int? = nil, date: Date = Date(), ext: String) -> String {
        let width = max(String(count).count, 1)
        let n = String(index)
        let padded = String(repeating: "0", count: max(0, width - n.count)) + n
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        var out = template.isEmpty ? "{name}" : template
        out = out.replacingOccurrences(of: "{name}", with: name)
            .replacingOccurrences(of: "{n}", with: padded)
            .replacingOccurrences(of: "{count}", with: String(count))
            .replacingOccurrences(of: "{start}", with: start.map(String.init) ?? "")
            .replacingOccurrences(of: "{end}", with: end.map(String.init) ?? "")
            .replacingOccurrences(of: "{page}", with: start.map(String.init) ?? padded)
            .replacingOccurrences(of: "{date}", with: f.string(from: date))
        return sanitize(out, fallback: name) + "." + ext
    }

    /// Removes characters Files, FAT32 and exFAT drives refuse.
    public static func sanitize(_ s: String, fallback: String = "Document") -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var out = s.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined()
        out = out.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if out.isEmpty { out = fallback.isEmpty ? "Document" : fallback }
        if out.count > 200 { out = String(out.prefix(200)) }
        return out
    }
}
