import Foundation
import NexCore

/// Rules applied in order to every file name (the extension is kept unless `newExtension` is set).
public struct RenameRules: Codable, Sendable, Equatable {
    public enum Case: String, Codable, CaseIterable, Sendable, Identifiable {
        case unchanged, lower, upper, title
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .unchanged: "Unchanged"
            case .lower: "lowercase"
            case .upper: "UPPERCASE"
            case .title: "Title Case"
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
    public var prefix = ""
    public var suffix = ""
    public var caseStyle: Case = .unchanged
    public var numbers: NumberPosition = .none
    public var start = 1
    public var digits = 2
    public var separator = " "
    /// Name used with `numbers == .replace` ("Photo" → "Photo 01").
    public var baseName = "File"
    public var datePrefix = false
    /// "" = keep. Without the dot.
    public var newExtension = ""
    public var trimSpaces = true
    public init() {}
}

/// One planned rename.
public struct RenamePlan: Sendable, Identifiable, Equatable {
    public var id: URL { url }
    public let url: URL
    public let newName: String
    public var problem: String?
    public var changes: Bool { newName != url.lastPathComponent }
}

public enum BatchRename {
    /// Works out every new name and flags clashes and invalid names.
    public static func plan(_ urls: [URL], rules: RenameRules, dates: [URL: Date] = [:]) -> [RenamePlan] {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        var plans: [RenamePlan] = []
        for (i, url) in urls.enumerated() {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            let original = url.lastPathComponent
            var ext = isDir ? "" : (original as NSString).pathExtension
            var stem = isDir || ext.isEmpty ? original : (original as NSString).deletingPathExtension
            if !rules.find.isEmpty {
                if rules.useRegex {
                    if let re = try? NSRegularExpression(pattern: rules.find, options: rules.ignoreCase ? [.caseInsensitive] : []) {
                        stem = re.stringByReplacingMatches(in: stem, range: NSRange(stem.startIndex..., in: stem), withTemplate: rules.replace)
                    }
                } else {
                    stem = stem.replacingOccurrences(of: rules.find, with: rules.replace, options: rules.ignoreCase ? [.caseInsensitive] : [])
                }
            }
            switch rules.caseStyle {
            case .unchanged: break
            case .lower: stem = stem.lowercased()
            case .upper: stem = stem.uppercased()
            case .title: stem = stem.capitalized
            }
            let number = String(format: "%0\(max(1, min(rules.digits, 8)))d", rules.start + i)
            switch rules.numbers {
            case .none: break
            case .prefix: stem = number + rules.separator + stem
            case .suffix: stem = stem + rules.separator + number
            case .replace: stem = rules.baseName + rules.separator + number
            }
            stem = rules.prefix + stem + rules.suffix
            if rules.datePrefix {
                let date = dates[url] ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                stem = df.string(from: date) + " " + stem
            }
            if rules.trimSpaces {
                stem = stem.trimmingCharacters(in: .whitespaces)
                while stem.contains("  ") { stem = stem.replacingOccurrences(of: "  ", with: " ") }
            }
            let newExt = rules.newExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            if !isDir, !newExt.isEmpty { ext = newExt }
            let name = ext.isEmpty ? stem : stem + "." + ext
            plans.append(RenamePlan(url: url, newName: name))
        }
        // Problems: invalid names and clashes (with each other or with files that stay).
        var counts: [String: Int] = [:]
        for p in plans { counts[p.url.deletingLastPathComponent().path + "/" + p.newName.lowercased(), default: 0] += 1 }
        let renamed = Set(plans.filter(\.changes).map { $0.url.standardizedFileURL.path.lowercased() })
        for i in plans.indices {
            let p = plans[i]
            guard p.changes else { continue }
            if !FileOps.isValidName(p.newName) { plans[i].problem = "Invalid name"; continue }
            let key = p.url.deletingLastPathComponent().path + "/" + p.newName.lowercased()
            if counts[key, default: 0] > 1 { plans[i].problem = "Same name as another file"; continue }
            let dest = p.url.deletingLastPathComponent().appendingPathComponent(p.newName)
            let destPath = dest.standardizedFileURL.path.lowercased()
            let caseOnly = destPath == p.url.standardizedFileURL.path.lowercased()
            if !caseOnly, FileManager.default.fileExists(atPath: dest.path), !renamed.contains(destPath) {
                plans[i].problem = "A file with this name exists"
            }
        }
        return plans
    }

    /// Applies the plans that change something and have no problem. Two passes (through temporary names)
    /// so swaps like a→b, b→a work. Returns the new URLs.
    public static func apply(_ plans: [RenamePlan]) throws -> [URL] {
        let fm = FileManager.default
        let todo = plans.filter { $0.changes && $0.problem == nil }
        var temps: [(URL, RenamePlan)] = []
        for p in todo {
            let tmp = p.url.deletingLastPathComponent().appendingPathComponent(".nexrename-\(UUID().uuidString)")
            try fm.moveItem(at: p.url, to: tmp)
            temps.append((tmp, p))
        }
        var out: [URL] = []
        for (tmp, p) in temps {
            let dest = p.url.deletingLastPathComponent().appendingPathComponent(p.newName)
            do {
                try fm.moveItem(at: tmp, to: dest)
                out.append(dest)
            } catch {
                try? fm.moveItem(at: tmp, to: p.url)
                throw JobFailure("Couldn't rename \(p.url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return out
    }
}

/// Folder scans for the Duplicate Finder, Large File Finder and Storage Stats.
public enum FolderScan {
    public struct File: Sendable, Hashable, Identifiable {
        public var id: URL { url }
        public let url: URL
        public let size: Int64
        public let modified: Date
        public let kind: FileKind
    }

    public enum FileKind: String, Sendable, CaseIterable, Identifiable {
        case images, videos, audio, documents, archives, code, other
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
        public var symbol: String {
            switch self {
            case .images: "photo"
            case .videos: "film"
            case .audio: "waveform"
            case .documents: "doc.richtext"
            case .archives: "archivebox"
            case .code: "chevron.left.forwardslash.chevron.right"
            case .other: "doc"
            }
        }

        static func of(_ url: URL) -> FileKind {
            let e = url.pathExtension.lowercased()
            if ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp", "raw", "dng", "cr2", "nef", "arw", "avif", "svg"].contains(e) { return .images }
            if ["mov", "mp4", "m4v", "mkv", "avi", "webm", "3gp", "wmv", "flv", "mts", "m2ts"].contains(e) { return .videos }
            if ["mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "ogg", "opus", "caf", "wma", "alac"].contains(e) { return .audio }
            if ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "txt", "rtf", "md", "csv", "epub", "odt", "ods", "odp"].contains(e) { return .documents }
            if ArchiveFiles.isArchive(url) { return .archives }
            if ["swift", "js", "ts", "py", "c", "h", "cpp", "java", "kt", "go", "rs", "rb", "php", "html", "css", "json", "xml", "yml", "yaml", "sh"].contains(e) { return .code }
            return .other
        }
    }

    /// Every regular file under `folder` (hidden files and packages' insides skipped).
    public static func files(in folder: URL, cancel: CancelFlag? = nil, progress: ((Int) -> Void)? = nil) throws -> [File] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [File] = []
        for case let url as URL in e {
            if cancel?.isCancelled == true { throw CancellationError() }
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, v.isSymbolicLink != true else { continue }
            out.append(File(url: url, size: Int64(v.fileSize ?? v.totalFileAllocatedSize ?? 0),
                            modified: v.contentModificationDate ?? .distantPast, kind: FileKind.of(url)))
            if out.count % 500 == 0 { progress?(out.count) }
        }
        return out
    }
}
