import Foundation
import NexCore

/// One step of the rename rule stack. Rules apply in order to the name without its extension
/// (except Change Extension).
public enum RenameRule: Codable, Sendable, Hashable, Identifiable {
    case replace(find: String, with: String, caseSensitive: Bool)
    case regex(pattern: String, template: String)
    case prefix(String)
    case suffix(String)
    case number(start: Int, step: Int, padding: Int, atStart: Bool, separator: String)
    case changeCase(CaseStyle)
    case date(source: DateSource, format: String, atStart: Bool, separator: String)
    case remove(characters: String)
    case trim
    case transliterate
    case changeExtension(String)

    public enum CaseStyle: String, Codable, Sendable, CaseIterable, Identifiable {
        case lower, upper, title, sentence
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .lower: "lowercase"
            case .upper: "UPPERCASE"
            case .title: "Title Case"
            case .sentence: "Sentence case"
            }
        }
    }

    public enum DateSource: String, Codable, Sendable, CaseIterable, Identifiable {
        case fileDate, dateTaken, today
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .fileDate: "File Date"
            case .dateTaken: "Date Taken (photos)"
            case .today: "Today"
            }
        }
    }

    public var id: String { String(describing: self) }

    public var title: String {
        switch self {
        case .replace: "Replace Text"
        case .regex: "Regex Replace"
        case .prefix: "Add Prefix"
        case .suffix: "Add Suffix"
        case .number: "Numbers"
        case .changeCase: "Change Case"
        case .date: "Insert Date"
        case .remove: "Remove Characters"
        case .trim: "Trim Spaces"
        case .transliterate: "Remove Accents"
        case .changeExtension: "Change Extension"
        }
    }

    /// Rules to offer in the "Add Rule" menu, with starting values.
    public static let templates: [RenameRule] = [
        .replace(find: "", with: "", caseSensitive: false),
        .regex(pattern: "(\\d+)", template: "#$1"),
        .prefix(""),
        .suffix(""),
        .number(start: 1, step: 1, padding: 3, atStart: false, separator: "_"),
        .changeCase(.lower),
        .date(source: .dateTaken, format: "yyyy-MM-dd", atStart: true, separator: "_"),
        .remove(characters: ""),
        .trim,
        .transliterate,
        .changeExtension("jpg"),
    ]
}

/// What the rules need to know about one file.
public struct RenameItem: Sendable, Hashable {
    public var url: URL
    public var modified: Date?
    public var taken: Date?
    public init(url: URL, modified: Date? = nil, taken: Date? = nil) { self.url = url; self.modified = modified; self.taken = taken }

    public static func read(_ url: URL) -> RenameItem {
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return RenameItem(url: url, modified: modified, taken: ImageLoader.isImage(url) ? ImageLoader.dateTaken(url) : nil)
    }
}

public enum RenameCollision: String, Codable, Sendable, CaseIterable, Identifiable {
    case addSuffix, skip, stop
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .addSuffix: "Add a Number"
        case .skip: "Skip the File"
        case .stop: "Stop"
        }
    }
}

public enum BatchRename {
    /// New file names (with extension) for `items` in order. Pure: no file system access.
    public static func newNames(_ items: [RenameItem], rules: [RenameRule], now: Date = Date()) -> [String] {
        items.enumerated().map { index, item in
            var base = item.url.deletingPathExtension().lastPathComponent
            var ext = item.url.pathExtension
            for rule in rules {
                apply(rule, base: &base, ext: &ext, index: index, item: item, now: now)
            }
            let clean = NameTemplate.sanitize(base, fallback: "File")
            return ext.isEmpty ? clean : clean + "." + ext
        }
    }

    static func apply(_ rule: RenameRule, base: inout String, ext: inout String, index: Int, item: RenameItem, now: Date) {
        switch rule {
        case .replace(let find, let with, let caseSensitive):
            guard !find.isEmpty else { return }
            base = base.replacingOccurrences(of: find, with: with, options: caseSensitive ? [] : [.caseInsensitive])
        case .regex(let pattern, let template):
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            base = re.stringByReplacingMatches(in: base, range: NSRange(base.startIndex..., in: base), withTemplate: template)
        case .prefix(let p):
            base = p + base
        case .suffix(let s):
            base += s
        case .number(let start, let step, let padding, let atStart, let separator):
            let n = start + index * step
            var s = String(abs(n))
            if s.count < padding { s = String(repeating: "0", count: padding - s.count) + s }
            if n < 0 { s = "-" + s }
            base = atStart ? s + separator + base : base + separator + s
        case .changeCase(let style):
            switch style {
            case .lower: base = base.lowercased()
            case .upper: base = base.uppercased()
            case .title: base = base.capitalized
            case .sentence: base = base.prefix(1).uppercased() + base.dropFirst().lowercased()
            }
        case .date(let source, let format, let atStart, let separator):
            let date: Date?
            switch source {
            case .fileDate: date = item.modified
            case .dateTaken: date = item.taken ?? item.modified
            case .today: date = now
            }
            guard let date else { return }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = format.isEmpty ? "yyyy-MM-dd" : format
            let s = f.string(from: date)
            if base.isEmpty { base = s } else { base = atStart ? s + separator + base : base + separator + s }
        case .remove(let characters):
            guard !characters.isEmpty else { return }
            let set = Set(characters)
            base.removeAll { set.contains($0) }
        case .trim:
            base = base.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        case .transliterate:
            base = base.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"), reverse: false) ?? base
        case .changeExtension(let e):
            ext = e.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        }
    }

    /// Indexes whose new name clashes with another new name or with a file that isn't being renamed.
    public static func conflicts(_ items: [RenameItem], newNames: [String], existing: Set<String>) -> Set<Int> {
        let renamedAway = Set(items.map { $0.url.lastPathComponent.lowercased() })
        var seen: [String: Int] = [:]
        var out = Set<Int>()
        for (i, name) in newNames.enumerated() {
            let key = name.lowercased()
            if let j = seen[key] { out.insert(i); out.insert(j) }
            seen[key] = i
            if existing.contains(key), !renamedAway.contains(key) { out.insert(i) }
        }
        return out
    }
}

/// Renames files in place (inside a folder the app can write: one picked with "Choose Folder" or the app's own).
public struct BatchRenameOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var rules: [RenameRule] = [.number(start: 1, step: 1, padding: 3, atStart: false, separator: "_")]
        public var collision: RenameCollision = .addSuffix
        public init() {}
    }

    /// Old URL → new URL of a finished rename, for Undo.
    public struct Record: Sendable, Codable, Equatable {
        public var renamed: [URL: URL]
    }

    public let folder: URL
    public let items: [RenameItem]
    public var toolID: String { BatchRenameTool.id }
    public init(folder: URL, items: [RenameItem]) { self.folder = folder; self.items = items }

    public func run(options: Options, context: JobContext) async throws -> Record {
        let names = BatchRename.newNames(items, rules: options.rules)
        return try SecurityScoped.access(folder) {
            let fm = FileManager.default
            let existing = Set(((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).map { $0.lowercased() })
            let clashes = BatchRename.conflicts(items, newNames: names, existing: existing)
            if options.collision == .stop, !clashes.isEmpty {
                throw DocsError.nothingToDo("\(clashes.count.counted("name")) would clash. Change the rules or choose another collision option.")
            }
            // Two passes through temporary names, so "a→b, b→a" swaps work.
            var temps: [(URL, URL, String)] = []
            for (i, item) in items.enumerated() {
                try context.checkCancellation()
                let newName = names[i]
                if newName == item.url.lastPathComponent { continue }
                if clashes.contains(i), options.collision == .skip { continue }
                let temp = item.url.deletingLastPathComponent().appendingPathComponent(".nexrename-\(UUID().uuidString)")
                try fm.moveItem(at: item.url, to: temp)
                temps.append((item.url, temp, newName))
            }
            var record = Record(renamed: [:])
            for (i, (old, temp, newName)) in temps.enumerated() {
                context.report(Double(i) / Double(max(temps.count, 1)), newName)
                let dir = old.deletingLastPathComponent()
                var target = dir.appendingPathComponent(newName)
                if fm.fileExists(atPath: target.path) {
                    target = NexPaths.uniqueURL(in: dir, fileName: newName)
                }
                do {
                    try fm.moveItem(at: temp, to: target)
                } catch {
                    try? fm.moveItem(at: temp, to: old) // put it back
                    throw error
                }
                record.renamed[old] = target
            }
            return record
        }
    }

    /// Puts names back after a rename.
    public static func undo(_ record: Record, folder: URL) throws -> Int {
        try SecurityScoped.access(folder) {
            let fm = FileManager.default
            var temps: [(URL, URL)] = []
            for (old, new) in record.renamed where fm.fileExists(atPath: new.path) {
                let temp = new.deletingLastPathComponent().appendingPathComponent(".nexrename-\(UUID().uuidString)")
                try fm.moveItem(at: new, to: temp)
                temps.append((temp, old))
            }
            for (temp, old) in temps {
                let target = fm.fileExists(atPath: old.path) ? NexPaths.uniqueURL(in: old.deletingLastPathComponent(), fileName: old.lastPathComponent) : old
                try fm.moveItem(at: temp, to: target)
            }
            return temps.count
        }
    }
}
