import Foundation

/// UI-free metadata of one tool. The SwiftUI side (NexUI.ToolDescriptor) wraps it with a view builder.
public struct ToolInfo: Identifiable, Hashable, Sendable {
    /// Stable id, "<category>.<name>", e.g. "documents.hash". Stored in favorites/history/deep links: never change it.
    public let id: String
    public let title: String
    public let subtitle: String
    /// SF Symbol name.
    public let symbol: String
    public let category: ToolCategory
    /// Extra words the global search matches (synonyms, format names, abbreviations).
    public let keywords: [String]

    public init(id: String, title: String, subtitle: String, symbol: String, category: ToolCategory, keywords: [String] = []) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.category = category
        self.keywords = keywords
    }

    /// True when the id has the "<category>.<name>" shape with lowercase letters, digits and dashes.
    public var hasValidID: Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == Substring(category.rawValue), !parts[1].isEmpty else { return false }
        return parts[1].allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
    }
}
