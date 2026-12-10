import Foundation

/// Anything the global search can find: tools, settings pages, files later.
public struct SearchItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, Hashable { case tool, setting }
    public let id: String
    public let kind: Kind
    public let title: String
    public let subtitle: String
    public let symbol: String
    public let keywords: [String]

    public init(id: String, kind: Kind, title: String, subtitle: String, symbol: String, keywords: [String] = []) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.keywords = keywords
    }

    public init(tool: ToolInfo) {
        self.init(id: tool.id, kind: .tool, title: tool.title, subtitle: tool.subtitle, symbol: tool.symbol,
                  keywords: tool.keywords + [tool.category.title, tool.category.shortTitle])
    }
}

/// Ranked, typo-tolerant search used by the Search tab and the Tools filter.
public enum SearchRanker {
    /// Folds case and diacritics and turns punctuation into spaces.
    public static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var out = ""
        out.reserveCapacity(folded.count)
        for ch in folded {
            if ch.isLetter || ch.isNumber { out.append(ch) } else { out.append(" ") }
        }
        return out.split(separator: " ").joined(separator: " ")
    }

    /// Score of one item for a query; 0 means no match. Every query word must match somewhere.
    public static func score(_ item: SearchItem, query: String) -> Int {
        let words = normalize(query).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return 0 }
        let title = normalize(item.title)
        let titleWords = title.split(separator: " ").map(String.init)
        let subtitle = normalize(item.subtitle)
        let keywords = item.keywords.map(normalize)
        var total = 0
        for word in words {
            var best = 0
            if title == word { best = 100 }
            else if titleWords.contains(where: { $0.hasPrefix(word) }) { best = 60 }
            else if title.contains(word) { best = 40 }
            else if keywords.contains(where: { $0 == word }) { best = 35 }
            else if keywords.contains(where: { $0.split(separator: " ").contains(where: { $0.hasPrefix(word) }) }) { best = 25 }
            else if subtitle.contains(word) { best = 15 }
            else if word.count >= 4, titleWords.contains(where: { isWithinOneEdit($0.prefix(word.count + 1), word) || isWithinOneEdit($0, word) }) { best = 10 }
            if best == 0 { return 0 }
            total += best
        }
        return total
    }

    /// Items matching the query, best first; ties keep title order.
    public static func rank(_ items: [SearchItem], query: String, limit: Int = 50) -> [SearchItem] {
        items.compactMap { item -> (SearchItem, Int)? in
            let s = score(item, query: query)
            return s > 0 ? (item, s) : nil
        }
        .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title.localizedStandardCompare($1.0.title) == .orderedAscending }
        .prefix(limit)
        .map(\.0)
    }

    /// One insertion, deletion or substitution apart (cheap typo tolerance).
    static func isWithinOneEdit<S: StringProtocol, T: StringProtocol>(_ a: S, _ b: T) -> Bool {
        let a = Array(a), b = Array(b)
        if abs(a.count - b.count) > 1 { return false }
        var i = 0, j = 0, edits = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if a.count > b.count { i += 1 } else if a.count < b.count { j += 1 } else { i += 1; j += 1 }
        }
        edits += (a.count - i) + (b.count - j)
        return edits <= 1
    }
}
