import Foundation
import ImageIO
import UniformTypeIdentifiers
import NexCore

// Rename engine (rule stack, conflict check, swap-safe two-pass rename, undo), adopted from the Documents
// group, plus the simple form the Batch Rename screen edits (RenameRules → rule stack).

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

    /// EXIF DateTimeOriginal of a photo (nil for other files).
    static func photoDate(_ url: URL) -> Date? {
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f.date(from: s)
    }

    public static func read(_ url: URL) -> RenameItem {
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return RenameItem(url: url, modified: modified, taken: photoDate(url))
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
            let clean = sanitize(base)
            return ext.isEmpty ? clean : clean + "." + ext
        }
    }

    /// Replaces characters Files can't use, trims dots and spaces, caps the length.
    static func sanitize(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var out = s.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined()
        out = out.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if out.isEmpty { out = "File" }
        if out.count > 200 { out = String(out.prefix(200)) }
        return out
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


/// The Batch Rename screen's form. `stack` turns it into engine rules, applied in a fixed order.
public struct RenameRules: Codable, Sendable, Equatable {
    public enum Case: String, Codable, CaseIterable, Sendable, Identifiable {
        case unchanged, lower, upper, title, sentence
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .unchanged: "Unchanged"
            case .lower: "lowercase"
            case .upper: "UPPERCASE"
            case .title: "Title Case"
            case .sentence: "Sentence case"
            }
        }
    }
    public enum NumberPosition: String, Codable, CaseIterable, Sendable, Identifiable {
        case none, prefix, suffix, replace
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .none: "No Numbers"
            case .prefix: "Before the Name"
            case .suffix: "After the Name"
            case .replace: "Replace the Name"
            }
        }
    }

    public var find = ""
    public var replace = ""
    public var useRegex = false
    public var ignoreCase = true
    public var removeCharacters = ""
    public var removeAccents = false
    public var prefix = ""
    public var suffix = ""
    public var caseStyle: Case = .unchanged
    public var numbers: NumberPosition = .none
    public var start = 1
    public var step = 1
    public var digits = 2
    public var separator = " "
    /// Name used with `numbers == .replace` ("Photo" → "Photo 01"); may be empty with a date.
    public var baseName = "File"
    public var datePrefix = false
    public var dateSource: RenameRule.DateSource = .fileDate
    public var dateFormat = "yyyy-MM-dd"
    /// "" = keep. Without the dot.
    public var newExtension = ""
    public var trimSpaces = true
    /// Only rename files with these extensions ("jpg, heic"); "" = every file.
    public var fileTypes = ""
    public var collision: RenameCollision = .addSuffix
    public init() {}

    /// The same rules as an engine rule stack.
    public var stack: [RenameRule] {
        var r: [RenameRule] = []
        if !find.isEmpty {
            if useRegex {
                r.append(.regex(pattern: (ignoreCase ? "(?i)" : "") + find, template: replace))
            } else {
                r.append(.replace(find: find, with: replace, caseSensitive: !ignoreCase))
            }
        }
        if !removeCharacters.isEmpty { r.append(.remove(characters: removeCharacters)) }
        if removeAccents { r.append(.transliterate) }
        switch caseStyle {
        case .unchanged: break
        case .lower: r.append(.changeCase(.lower))
        case .upper: r.append(.changeCase(.upper))
        case .title: r.append(.changeCase(.title))
        case .sentence: r.append(.changeCase(.sentence))
        }
        if numbers == .replace {
            r.append(.regex(pattern: "^.*$", template: NSRegularExpression.escapedTemplate(for: baseName)))
        }
        if datePrefix {
            r.append(.date(source: dateSource, format: dateFormat, atStart: true, separator: numbers == .replace && baseName.isEmpty ? "" : " "))
        }
        let pad = max(1, min(digits, 8))
        switch numbers {
        case .none: break
        case .prefix: r.append(.number(start: start, step: step, padding: pad, atStart: true, separator: separator))
        case .suffix, .replace: r.append(.number(start: start, step: step, padding: pad, atStart: false, separator: separator))
        }
        if !prefix.isEmpty { r.append(.prefix(prefix)) }
        if !suffix.isEmpty { r.append(.suffix(suffix)) }
        if trimSpaces { r.append(.trim) }
        let ext = newExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if !ext.isEmpty { r.append(.changeExtension(ext)) }
        return r
    }

    /// Extensions from `fileTypes`, lowercased, without dots.
    public var fileTypeSet: Set<String> {
        Set(fileTypes.lowercased().split(whereSeparator: { ",; ".contains($0) })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter { !$0.isEmpty })
    }

    /// Built-in presets.
    public static var presets: [(String, RenameRules)] {
        var photos = RenameRules()
        photos.numbers = .replace
        photos.baseName = ""
        photos.datePrefix = true
        photos.dateSource = .dateTaken
        photos.separator = "_"
        photos.digits = 3
        photos.fileTypes = "jpg, jpeg, heic, png, dng, mov, mp4"
        var clean = RenameRules()
        clean.removeAccents = true
        clean.find = "_"
        clean.replace = " "
        clean.caseStyle = .title
        var lower = RenameRules()
        lower.removeAccents = true
        lower.caseStyle = .lower
        lower.find = " "
        lower.replace = "-"
        return [("Photos by Date", photos), ("Clean Names", clean), ("web-safe-names", lower)]
    }
}

/// One planned rename, for the preview.
public struct RenamePlan: Sendable, Identifiable, Equatable {
    public var id: URL { url }
    public let url: URL
    public let newName: String
    public var problem: String?
    public var changes: Bool { newName != url.lastPathComponent }
}

extension BatchRename {
    /// Files of `urls` that the rules rename (file-type filter applied; folders are left alone).
    public static func eligible(_ urls: [URL], rules: RenameRules) -> [URL] {
        let types = rules.fileTypeSet
        return urls.filter { u in
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            return !isDir && (types.isEmpty || types.contains(u.pathExtension.lowercased()))
        }
    }

    /// Preview of every new name, with clashes and invalid names flagged.
    public static func plan(_ urls: [URL], rules: RenameRules) -> [RenamePlan] {
        let items = eligible(urls, rules: rules).map { RenameItem.read($0) }
        let names = newNames(items, rules: rules.stack)
        var existing = Set<String>()
        for dir in Set(items.map { $0.url.deletingLastPathComponent() }) {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] { existing.insert(n.lowercased()) }
        }
        let clashes = conflicts(items, newNames: names, existing: existing)
        return items.enumerated().map { i, item in
            var p = RenamePlan(url: item.url, newName: names[i])
            if p.changes {
                if names[i].hasPrefix(".") || names[i].count > 255 { p.problem = "Invalid name" }
                else if clashes.contains(i) {
                    switch rules.collision {
                    case .addSuffix: p.problem = "Name taken: a number is added"
                    case .skip: p.problem = "Name taken: skipped"
                    case .stop: p.problem = "Name taken"
                    }
                }
            }
            return p
        }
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
                throw JobFailure("\(clashes.count) name\(clashes.count == 1 ? "" : "s") would clash. Change the rules or choose another collision option.")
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
