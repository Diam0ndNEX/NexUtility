import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

// MARK: - Statistics

public struct TextStats: Equatable, Sendable {
    public var characters = 0
    public var charactersNoSpaces = 0
    public var words = 0
    public var sentences = 0
    public var paragraphs = 0
    public var lines = 0
    public var bytesUTF8 = 0
    public var uniqueWords = 0
    public var topWords: [(word: String, count: Int)] = []
    public var language: String?

    /// Reading at 238 words per minute, speaking at 150 (common averages).
    public var readingSeconds: Int { Int((Double(words) / 238.0 * 60).rounded()) }
    public var speakingSeconds: Int { Int((Double(words) / 150.0 * 60).rounded()) }

    public static func == (a: TextStats, b: TextStats) -> Bool {
        a.characters == b.characters && a.words == b.words && a.sentences == b.sentences && a.lines == b.lines
            && a.paragraphs == b.paragraphs && a.charactersNoSpaces == b.charactersNoSpaces
    }

    public static func duration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) s" }
        let m = seconds / 60, s = seconds % 60
        if m < 60 { return s == 0 ? "\(m) min" : "\(m) min \(s) s" }
        return "\(m / 60) h \(m % 60) min"
    }

    public static func compute(_ text: String, topCount: Int = 10, detectLanguage: Bool = true) -> TextStats {
        var s = TextStats()
        s.characters = text.count
        s.charactersNoSpaces = text.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) }
        s.bytesUTF8 = text.utf8.count
        guard !text.isEmpty else { return s }
        s.lines = text.reduce(1) { $0 + ($1.isNewline ? 1 : 0) }
        // Paragraphs: blocks of non-empty lines separated by blank lines.
        var paragraphs = 0, inParagraph = false
        text.enumerateLines { line, _ in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { inParagraph = false }
            else if !inParagraph { inParagraph = true; paragraphs += 1 }
        }
        s.paragraphs = paragraphs
        var counts: [String: Int] = [:]
        var words = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .localized]) { sub, _, _, _ in
            guard let w = sub else { return }
            words += 1
            counts[w.lowercased(), default: 0] += 1
        }
        s.words = words
        s.uniqueWords = counts.count
        s.topWords = counts.filter { $0.key.count > 1 && !$0.key.allSatisfy(\.isNumber) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(topCount).map { (word: $0.key, count: $0.value) }
        var sentences = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .localized]) { sub, _, _, _ in
            if let sub, sub.contains(where: { $0.isLetter || $0.isNumber }) { sentences += 1 }
        }
        s.sentences = sentences
        #if canImport(NaturalLanguage)
        if detectLanguage, words >= 3 {
            let r = NLLanguageRecognizer()
            r.processString(String(text.prefix(5000)))
            if let lang = r.dominantLanguage, lang != .undetermined {
                s.language = Locale.current.localizedString(forLanguageCode: lang.rawValue) ?? lang.rawValue
            }
        }
        #endif
        return s
    }
}

// MARK: - Case

public enum CaseStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case upper, lower, title, sentence, camel, pascal, snake, kebab, constant, alternating
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .upper: "UPPER CASE"
        case .lower: "lower case"
        case .title: "Title Case"
        case .sentence: "Sentence case"
        case .camel: "camelCase"
        case .pascal: "PascalCase"
        case .snake: "snake_case"
        case .kebab: "kebab-case"
        case .constant: "CONSTANT_CASE"
        case .alternating: "aLtErNaTiNg"
        }
    }

    /// Converts every line separately so line structure survives (one identifier per line is common).
    public func apply(_ text: String) -> String {
        switch self {
        case .upper: return text.uppercased()
        case .lower: return text.lowercased()
        case .title: return Self.titleCase(text)
        case .sentence: return Self.sentenceCase(text)
        case .alternating:
            var upper = false
            return String(text.map { c -> Character in
                guard c.isLetter else { return c }
                defer { upper.toggle() }
                return Character(upper ? c.uppercased() : c.lowercased())
            })
        case .camel, .pascal, .snake, .kebab, .constant:
            return text.components(separatedBy: "\n").map { line -> String in
                let lead = line.prefix { $0 == " " || $0 == "\t" }
                let words = Self.words(in: line)
                guard !words.isEmpty else { return line }
                return String(lead) + join(words)
            }.joined(separator: "\n")
        }
    }

    private func join(_ words: [String]) -> String {
        switch self {
        case .camel:
            return words.enumerated().map { $0 == 0 ? $1.lowercased() : Self.capitalized($1) }.joined()
        case .pascal: return words.map(Self.capitalized).joined()
        case .snake: return words.map { $0.lowercased() }.joined(separator: "_")
        case .kebab: return words.map { $0.lowercased() }.joined(separator: "-")
        case .constant: return words.map { $0.uppercased() }.joined(separator: "_")
        default: return words.joined(separator: " ")
        }
    }

    static func capitalized(_ w: String) -> String {
        guard let f = w.first else { return w }
        return f.uppercased() + w.dropFirst().lowercased()
    }

    /// Splits identifiers and phrases into words: separators, camelCase humps and acronyms ("HTMLParser" → HTML, Parser).
    public static func words(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            if !(c.isLetter || c.isNumber) {
                if !current.isEmpty { words.append(current); current = "" }
                continue
            }
            if let last = current.last {
                let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
                let lowerToUpper = (last.isLowercase || last.isNumber) && c.isUppercase
                let acronymEnd = last.isUppercase && c.isUppercase && (next?.isLowercase ?? false)
                if lowerToUpper || acronymEnd { words.append(current); current = "" }
            }
            current.append(c)
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    static func titleCase(_ text: String) -> String {
        var out = ""
        var atWordStart = true
        for c in text {
            if c.isLetter || c.isNumber || c == "'" || c == "’" {
                out += atWordStart ? c.uppercased() : c.lowercased()
                atWordStart = false
            } else {
                out.append(c)
                atWordStart = true
            }
        }
        return out
    }

    static func sentenceCase(_ text: String) -> String {
        var out = ""
        var capitalizeNext = true
        for c in text {
            if c.isLetter {
                out += capitalizeNext ? c.uppercased() : c.lowercased()
                capitalizeNext = false
            } else {
                out.append(c)
                if c == "." || c == "!" || c == "?" || c.isNewline { capitalizeNext = true }
            }
        }
        return out
    }
}

// MARK: - Pattern matching shared by line filters and find/replace

public struct TextPattern: Codable, Hashable, Sendable {
    public var text: String
    public var isRegex = false
    public var caseSensitive = false
    public var wholeWord = false

    public init(_ text: String, isRegex: Bool = false, caseSensitive: Bool = false, wholeWord: Bool = false) {
        self.text = text; self.isRegex = isRegex; self.caseSensitive = caseSensitive; self.wholeWord = wholeWord
    }

    public func regex() throws -> NSRegularExpression {
        var pattern = isRegex ? text : NSRegularExpression.escapedPattern(for: text)
        if wholeWord { pattern = "\\b(?:\(pattern))\\b" }
        var opts: NSRegularExpression.Options = []
        if !caseSensitive { opts.insert(.caseInsensitive) }
        do { return try NSRegularExpression(pattern: pattern, options: opts) }
        catch { throw TextToolError.badPattern }
    }
}

public enum TextToolError: LocalizedError, Equatable {
    case badPattern
    public var errorDescription: String? {
        switch self {
        case .badPattern: "The search pattern isn't a valid regular expression."
        }
    }
}

public enum FindReplace {
    /// Replaces every match. In regex mode the replacement may use $1, $2… Returns the text and the count.
    public static func replace(in text: String, pattern: TextPattern, with replacement: String) throws -> (String, Int) {
        guard !pattern.text.isEmpty else { return (text, 0) }
        let re = try pattern.regex()
        let range = NSRange(text.startIndex..., in: text)
        let count = re.numberOfMatches(in: text, range: range)
        let template = pattern.isRegex ? replacement : NSRegularExpression.escapedTemplate(for: replacement)
        return (re.stringByReplacingMatches(in: text, range: range, withTemplate: template), count)
    }

    public static func count(in text: String, pattern: TextPattern) -> Int {
        guard !pattern.text.isEmpty, let re = try? pattern.regex() else { return 0 }
        return re.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }
}

// MARK: - Line tools

public enum LineSort: String, Codable, CaseIterable, Sendable, Identifiable {
    case alphabetical, natural, length, random
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .alphabetical: "A to Z"
        case .natural: "Natural (2 before 10)"
        case .length: "By length"
        case .random: "Random"
        }
    }
}

// MARK: - Clean

public enum CleanOption: String, Codable, CaseIterable, Sendable, Identifiable {
    case trimLines, collapseSpaces, collapseBlankLines, straightQuotes, removeEmoji, removeInvisible, fixLineEndings, stripHTML, stripMarkdown
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .trimLines: "Trim spaces at line ends"
        case .collapseSpaces: "Collapse repeated spaces"
        case .collapseBlankLines: "Collapse blank lines"
        case .straightQuotes: "Smart quotes to straight"
        case .removeEmoji: "Remove emoji"
        case .removeInvisible: "Remove invisible characters"
        case .fixLineEndings: "Fix line endings (LF)"
        case .stripHTML: "Strip HTML tags"
        case .stripMarkdown: "Strip Markdown"
        }
    }
}

public enum TextClean {
    /// Zero-width and other invisible format characters that sneak in from web pages and chats.
    static let invisible: Set<UInt32> = [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0x00AD, 0x180E, 0x200E, 0x200F,
                                          0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x2061,
                                          0x2062, 0x2063, 0x2064, 0x034F, 0x115F, 0x1160, 0x3164, 0xFFA0]

    public static func apply(_ option: CleanOption, to text: String) -> String {
        switch option {
        case .trimLines:
            return text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        case .collapseSpaces:
            return text.replacingOccurrences(of: "[ \\t\\u00A0]{2,}", with: " ", options: .regularExpression)
        case .collapseBlankLines:
            return text.replacingOccurrences(of: "\\n[ \\t]*\\n([ \\t]*\\n)+", with: "\n\n", options: .regularExpression)
        case .straightQuotes:
            var s = text
            for (from, to) in [("“", "\""), ("”", "\""), ("„", "\""), ("«", "\""), ("»", "\""), ("‘", "'"), ("’", "'"), ("‚", "'"),
                               ("′", "'"), ("″", "\""), ("–", "-"), ("—", "-"), ("…", "...")] {
                s = s.replacingOccurrences(of: from, with: to)
            }
            return s
        case .removeEmoji:
            var out = ""
            for c in text where !isEmoji(c) { out.append(c) }
            return out
        case .removeInvisible:
            var scalars = String.UnicodeScalarView()
            for u in text.unicodeScalars where !invisible.contains(u.value) { scalars.append(u) }
            return String(scalars)
        case .fixLineEndings:
            return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        case .stripHTML:
            var s = text.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
            s = s.replacingOccurrences(of: "(?i)<br\\s*/?>|</p>|</div>|</li>|</h[1-6]>", with: "\n", options: .regularExpression)
            s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            return HTMLEntities.decode(s)
        case .stripMarkdown:
            var s = text
            let rules: [(String, String)] = [
                ("(?m)^```.*$", ""),                       // code fences
                ("!\\[([^\\]]*)\\]\\([^)]*\\)", "$1"),     // images
                ("\\[([^\\]]+)\\]\\([^)]*\\)", "$1"),      // links
                ("(?m)^\\s{0,3}#{1,6}\\s+", ""),           // headings
                ("(?m)^\\s{0,3}>\\s?", ""),                // quotes
                ("(?m)^\\s*([-*+]|\\d+\\.)\\s+\\[[ xX]\\]\\s+", ""), // task boxes
                ("(?m)^\\s*[-*+]\\s+", ""),                // bullets
                ("(?m)^\\s*(-{3,}|\\*{3,}|_{3,})\\s*$", ""), // rules
                ("(\\*\\*|__)(.+?)\\1", "$2"),             // bold
                ("(?<![\\w*])[*_](?!\\s)(.+?)(?<!\\s)[*_](?![\\w*])", "$1"), // italic
                ("~~(.+?)~~", "$1"),
                ("`([^`]+)`", "$1"),
            ]
            for (p, t) in rules { s = s.replacingOccurrences(of: p, with: t, options: .regularExpression) }
            return s
        }
    }

    static func isEmoji(_ c: Character) -> Bool {
        guard let first = c.unicodeScalars.first else { return false }
        if c.unicodeScalars.count == 1 {
            // Digits, # and * are "emoji" components but plain text on their own.
            return first.properties.isEmojiPresentation || (first.properties.isEmoji && first.value > 0x238C)
        }
        return c.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x20E3 }
            || first.properties.isEmoji && first.value > 0x238C
    }
}

// MARK: - Pipeline steps

/// One step of the Text Toolkit's stack. Codable so stacks can be saved as presets.
public enum TextAction: Codable, Hashable, Sendable, Identifiable {
    case changeCase(CaseStyle)
    case sortLines(LineSort, descending: Bool)
    case dedupeLines(caseSensitive: Bool)
    case removeEmptyLines
    case keepLines(TextPattern)
    case dropLines(TextPattern)
    case addPrefix(String)
    case addSuffix(String)
    case numberLines(start: Int, separator: String)
    case reverseLines
    case reverseText
    case joinLines(String)
    case splitLines(String)
    case replace(TextPattern, with: String)
    case clean(CleanOption)

    public var id: String { (try? String(decoding: JSONEncoder().encode(self), as: UTF8.self)) ?? title }

    public var title: String {
        switch self {
        case .changeCase(let c): "Case: \(c.title)"
        case .sortLines(let s, let d): "Sort: \(s.title)\(d && s != .random ? ", descending" : "")"
        case .dedupeLines(let cs): "Remove duplicates\(cs ? "" : " (ignore case)")"
        case .removeEmptyLines: "Remove empty lines"
        case .keepLines(let p): "Keep lines with “\(p.text)”"
        case .dropLines(let p): "Drop lines with “\(p.text)”"
        case .addPrefix(let s): "Prefix “\(s)”"
        case .addSuffix(let s): "Suffix “\(s)”"
        case .numberLines(let start, let sep): "Number lines from \(start)\(sep == ". " ? "" : " with “\(sep)”")"
        case .reverseLines: "Reverse line order"
        case .reverseText: "Reverse text"
        case .joinLines(let d): "Join lines with “\(TextAction.visible(d))”"
        case .splitLines(let d): "Split at “\(TextAction.visible(d))”"
        case .replace(let p, let r): "Replace “\(p.text)” with “\(r)”"
        case .clean(let o): o.title
        }
    }

    static func visible(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: "↵").replacingOccurrences(of: "\t", with: "⇥")
    }

    public func apply(_ text: String) throws -> String {
        var lines: [String] { text.components(separatedBy: "\n") }
        switch self {
        case .changeCase(let c): return c.apply(text)
        case .sortLines(let mode, let descending):
            var l = lines
            switch mode {
            case .alphabetical: l.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            case .natural: l.sort { $0.localizedStandardCompare($1) == .orderedAscending }
            case .length: l.sort { $0.count != $1.count ? $0.count < $1.count : $0 < $1 }
            case .random: l.shuffle(); return l.joined(separator: "\n")
            }
            if descending { l.reverse() }
            return l.joined(separator: "\n")
        case .dedupeLines(let caseSensitive):
            var seen = Set<String>()
            return lines.filter { seen.insert(caseSensitive ? $0 : $0.lowercased()).inserted }.joined(separator: "\n")
        case .removeEmptyLines:
            return lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
        case .keepLines(let p), .dropLines(let p):
            guard !p.text.isEmpty else { return text }
            let re = try p.regex()
            let keep: Bool = { if case .keepLines = self { return true } else { return false } }()
            return lines.filter { line in
                let hit = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
                return hit == keep
            }.joined(separator: "\n")
        case .addPrefix(let s): return lines.map { s + $0 }.joined(separator: "\n")
        case .addSuffix(let s): return lines.map { $0 + s }.joined(separator: "\n")
        case .numberLines(let start, let sep):
            let l = lines
            let width = String(start + l.count - 1).count
            return l.enumerated().map { i, line in
                let n = String(start + i)
                return String(repeating: " ", count: max(0, width - n.count)) + n + sep + line
            }.joined(separator: "\n")
        case .reverseLines: return lines.reversed().joined(separator: "\n")
        case .reverseText: return String(text.reversed())
        case .joinLines(let d): return lines.joined(separator: d)
        case .splitLines(let d):
            guard !d.isEmpty else { return text }
            return text.components(separatedBy: d).joined(separator: "\n")
        case .replace(let p, let r): return try FindReplace.replace(in: text, pattern: p, with: r).0
        case .clean(let o): return TextClean.apply(o, to: text)
        }
    }

    public static func run(_ actions: [TextAction], on text: String) throws -> String {
        try actions.reduce(text) { try $1.apply($0) }
    }
}
