import Foundation
import NexCore

/// Where extracted files go.
public enum ExtractDestination: String, Codable, CaseIterable, Sendable, Identifiable {
    case outputFolder, nextToArchive
    public var id: String { rawValue }
    public var title: String { self == .outputFolder ? "NexUtility Output" : "Next to the Archive" }
}

/// Whether to wrap the extracted files in a folder named after the archive.
public enum ExtractFolderRule: String, Codable, CaseIterable, Sendable, Identifiable {
    case smart, always, never
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .smart: "Smart (only when needed)"
        case .always: "Always"
        case .never: "Never"
        }
    }
}

/// Filename encodings people pick for old zips whose names come out garbled.
public enum NameEncoding: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto = "", cp437 = "CP437", cp850 = "CP850", cp1252 = "CP1252", latin1 = "ISO-8859-1", shiftJIS = "SHIFT_JIS",
         gbk = "GBK", big5 = "BIG5", eucKR = "EUC-KR", cp1251 = "CP1251", cp866 = "CP866", cp1250 = "CP1250",
         cp1253 = "CP1253", cp1254 = "CP1254", cp1255 = "CP1255", cp1256 = "CP1256", cp874 = "CP874"
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .auto: "Automatic"
        case .cp437: "DOS Latin US (CP437)"
        case .cp850: "DOS Latin 1 (CP850)"
        case .cp1252: "Windows Western (CP1252)"
        case .latin1: "ISO Latin 1"
        case .shiftJIS: "Japanese (Shift JIS)"
        case .gbk: "Chinese Simplified (GBK)"
        case .big5: "Chinese Traditional (Big5)"
        case .eucKR: "Korean (EUC-KR)"
        case .cp1251: "Cyrillic (CP1251)"
        case .cp866: "DOS Cyrillic (CP866)"
        case .cp1250: "Central European (CP1250)"
        case .cp1253: "Greek (CP1253)"
        case .cp1254: "Turkish (CP1254)"
        case .cp1255: "Hebrew (CP1255)"
        case .cp1256: "Arabic (CP1256)"
        case .cp874: "Thai (CP874)"
        }
    }
}

/// The result of extracting one or more archives.
public struct ExtractResult: Sendable {
    /// Top-level items written (a folder per archive, or the files themselves).
    public var outputs: [URL] = []
    public var fileCount = 0
    public var bytes: UInt64 = 0
    public var problems: [EntryReport] = []
    public var skippedExisting = 0
    public var notes: [String] = []
    public var archives = 0
}

/// Extracts archives (any format the engine reads, multi-part sets included) with safety checks.
public struct ExtractOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var encoding: NameEncoding = .auto
        public var existing: ExistingFiles = .keepBoth
        public var destination: ExtractDestination = .outputFolder
        public var folderRule: ExtractFolderRule = .smart
        public var flatten = false
        public var keepSymlinks = false
        public var keepDates = true
        public var extractNested = false
        public var deleteArchive = false
        /// Zip-bomb guard: stop when the output grows past 2000x the archive or past the free space.
        public var bombGuard = true
        public init() {}
    }

    /// Each element is one archive: its file, or every part of a multi-part set in order.
    public let archives: [[URL]]
    /// Not in Options so it never lands in History or presets.
    public let password: String?
    /// Only these entries (single archive). nil = everything.
    public let indices: [Int]?
    /// Overrides `Options.destination` (Files tab "Extract Here").
    public let folder: URL?
    /// Leading folder removed from entry paths (extracting a subfolder picked in the viewer).
    public let stripPrefix: String?
    public var toolID: String { ExtractTool.id }

    public init(archives: [[URL]], password: String? = nil, indices: [Int]? = nil, folder: URL? = nil, stripPrefix: String? = nil) {
        self.archives = archives
        self.password = password
        self.indices = indices
        self.folder = folder
        self.stripPrefix = stripPrefix
    }

    public func run(options: Options, context: JobContext) async throws -> ExtractResult {
        guard !archives.isEmpty else { throw JobFailure("Choose an archive.") }
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try extractAll(options: options, context: context, cancel: flag)
        } onCancel: { flag.cancel() }
    }

    private func extractAll(options: Options, context: JobContext, cancel: CancelFlag) throws -> ExtractResult {
        var result = ExtractResult()
        let count = archives.count
        for (i, volumes) in archives.enumerated() {
            try context.checkCancellation()
            guard let first = volumes.first else { continue }
            let missing = ArchiveFiles.missingParts(volumes)
            if !missing.isEmpty {
                throw ArchiveError.missingVolume("\(first.lastPathComponent): part \(missing.map(String.init).joined(separator: ", ")) is missing. Choose every part together.")
            }
            try FileAccess.accessing(volumes) {
                for v in volumes { try FileAccess.prepareForReading(v) }
                let work = context.workspace.appendingPathComponent("x\(i)", isDirectory: true)
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let progress: ArchiveProgress = { done, total, current in
                    let f = total > 0 ? Double(done) / Double(total) : 0
                    context.report((Double(i) + f) / Double(count), current.isEmpty ? first.lastPathComponent : current)
                }
                let one = try Self.extractOne(volumes, password: password, encoding: options.encoding, indices: indices,
                                              stripPrefix: stripPrefix, into: work, options: options, depth: 0,
                                              progress: progress, cancel: cancel)
                result.problems += one.problems
                result.fileCount += one.fileCount
                result.bytes += one.bytes
                result.notes += one.notes
                try context.checkCancellation()

                // Move the result out of the workspace.
                let base = try destinationFolder(for: first, options: options)
                let placed = try place(work, archiveName: ArchiveFiles.baseName(first), in: base, options: options,
                                       context: context, result: &result)
                result.outputs += placed
                result.archives += 1

                if options.deleteArchive, one.problems.isEmpty, indices == nil {
                    for v in volumes {
                        do { try FileManager.default.removeItem(at: v) } catch {
                            result.notes.append("Couldn't delete \(v.lastPathComponent): \(error.localizedDescription)")
                            break
                        }
                    }
                }
            }
        }
        return result
    }

    struct OneResult {
        var fileCount = 0
        var bytes: UInt64 = 0
        var problems: [EntryReport] = []
        var notes: [String] = []
    }

    /// Extracts one archive into `folder` (and, with extractNested, the archives inside it, 3 levels deep).
    static func extractOne(_ volumes: [URL], password: String?, encoding: NameEncoding, indices: [Int]?,
                           stripPrefix: String? = nil, into folder: URL, options: Options, depth: Int,
                           progress: ArchiveProgress?, cancel: CancelFlag) throws -> OneResult {
        var out = OneResult()
        let entries = try ArchiveEngine.list(volumes, password: password, charset: encoding.rawValue, cancel: cancel)
        if password?.isEmpty ?? true, entries.contains(where: \.isEncrypted) { throw ArchiveError.needsPassword }
        let chosen = indices.map(Set.init)
        let needed = entries.filter { !$0.isFolder && (chosen?.contains($0.index) ?? true) }.reduce(UInt64(0)) { $0 + $1.size }
        try DiskSpace.ensure(needed, at: folder)

        var s = EngineExtractSettings()
        s.existing = options.existing
        s.flatten = options.flatten
        s.keepSymlinks = options.keepSymlinks
        s.keepDates = options.keepDates
        s.indices = indices
        s.stripPrefix = (stripPrefix?.isEmpty ?? true) ? nil : stripPrefix
        if options.bombGuard {
            s.maxRatio = 2000
            if let free = DiskSpace.available(at: folder), free > 200 * 1024 * 1024 { s.maxTotalBytes = UInt64(free - 200 * 1024 * 1024) }
        }
        let (reports, _) = try ArchiveEngine.extract(volumes, password: password, charset: encoding.rawValue, to: folder,
                                                     settings: s, progress: progress, cancel: cancel)
        for r in reports {
            if r.outcome == .ok, let u = r.output {
                let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if !isDir {
                    out.fileCount += 1
                    out.bytes += UInt64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                }
            } else if r.outcome.isProblem || r.outcome == .skippedLink {
                out.problems.append(r)
            }
        }

        guard options.extractNested, depth < 3 else { return out }
        // Archives inside the archive: extract each next to itself into a folder, then remove the inner file.
        for inner in nestedArchives(in: folder) {
            if cancel.isCancelled { throw CancellationError() }
            let target = NexPaths.uniqueURL(in: inner.deletingLastPathComponent(), fileName: ArchiveFiles.baseName(inner))
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                let vols = ArchiveFiles.volumes(for: inner)
                var nestedOptions = options
                nestedOptions.flatten = false
                let r = try extractOne(vols, password: password, encoding: encoding, indices: nil, into: target,
                                       options: nestedOptions, depth: depth + 1, progress: progress, cancel: cancel)
                out.fileCount += r.fileCount - 1
                out.problems += r.problems
                out.notes += r.notes
                for v in vols { try? FileManager.default.removeItem(at: v) }
            } catch let e as CancellationError {
                throw e
            } catch {
                try? FileManager.default.removeItem(at: target)
                out.notes.append("Kept \(inner.lastPathComponent) packed: \(error.localizedDescription)")
            }
        }
        return out
    }

    /// Archives (first parts only) under `folder`, skipping app bundles and documents that are zips inside
    /// (ipa, apk, jar, epub, office files aren't in `ArchiveFiles.extensions` or are excluded here).
    static func nestedArchives(in folder: URL) -> [URL] {
        let skip: Set<String> = ["jar", "apk", "ipa", "xpi", "deb", "cbz", "cbr", "cb7"]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var found: [URL] = []
        var seenSets = Set<String>()
        for case let url as URL in e {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let ext = url.pathExtension.lowercased()
            guard ArchiveFiles.isArchive(url), !skip.contains(ext) else { continue }
            let set = ArchiveFiles.volumes(for: url)
            let key = set.first?.path ?? url.path
            if seenSets.insert(key).inserted, let first = set.first { found.append(first) }
        }
        return found
    }

    private func destinationFolder(for archive: URL, options: Options) throws -> URL {
        if let folder { return folder }
        switch options.destination {
        case .outputFolder: return NexPaths.defaultOutputFolder
        case .nextToArchive: return archive.deletingLastPathComponent()
        }
    }

    /// Moves what was extracted into `work` to `base`, following the folder rule. Returns the top-level items.
    private func place(_ work: URL, archiveName: String, in base: URL, options: Options, context: JobContext,
                       result: inout ExtractResult) throws -> [URL] {
        let fm = FileManager.default
        let top = (try? fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)) ?? []
        if top.isEmpty { return [] }
        var wrap: Bool
        switch options.folderRule {
        case .always: wrap = true
        case .never: wrap = false
        case .smart: wrap = top.count > 1
        }
        if options.flatten && top.count > 1 { wrap = true }
        if wrap {
            return [try context.commit(work, to: base, name: archiveName)]
        }
        var placed: [URL] = []
        for item in top {
            let dest = base.appendingPathComponent(item.lastPathComponent)
            if fm.fileExists(atPath: dest.path) {
                switch options.existing {
                case .skip:
                    result.skippedExisting += 1
                    continue
                case .replace:
                    placed.append(try context.commit(item, to: base, replace: true))
                    continue
                case .keepBoth:
                    break
                }
            }
            placed.append(try context.commit(item, to: base))
        }
        return placed
    }
}

/// Integrity test of one or more archives: decodes everything, checks CRCs, writes nothing.
public struct TestOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var encoding: NameEncoding = .auto
        public init() {}
    }

    public struct ArchiveReport: Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        public let entries: Int
        public let bytes: UInt64
        public let problems: [EntryReport]
        public let error: String?
        public var isOK: Bool { problems.isEmpty && error == nil }
    }

    public let archives: [[URL]]
    public let password: String?
    public var toolID: String { TestTool.id }

    public init(archives: [[URL]], password: String? = nil) { self.archives = archives; self.password = password }

    public func run(options: Options, context: JobContext) async throws -> [ArchiveReport] {
        guard !archives.isEmpty else { throw JobFailure("Choose an archive.") }
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try testAll(options: options, context: context, cancel: flag)
        } onCancel: { flag.cancel() }
    }

    private func testAll(options: Options, context: JobContext, cancel: CancelFlag) throws -> [ArchiveReport] {
        var out: [ArchiveReport] = []
        let count = archives.count
        for (i, volumes) in archives.enumerated() {
            try context.checkCancellation()
            guard let first = volumes.first else { continue }
            let name = first.lastPathComponent
            do {
                let report = try FileAccess.accessing(volumes) { () throws -> ArchiveReport in
                    for v in volumes { try FileAccess.prepareForReading(v) }
                    let entries = try ArchiveEngine.list(volumes, password: password, charset: options.encoding.rawValue, cancel: cancel)
                    if password?.isEmpty ?? true, entries.contains(where: \.isEncrypted) { throw ArchiveError.needsPassword }
                    let progress: ArchiveProgress = { done, total, current in
                        let f = total > 0 ? Double(done) / Double(total) : 0
                        context.report((Double(i) + f) / Double(count), current.isEmpty ? name : current)
                    }
                    let (reports, _) = try ArchiveEngine.extract(volumes, password: password, charset: options.encoding.rawValue,
                                                                 to: nil, progress: progress, cancel: cancel)
                    let files = entries.filter { !$0.isFolder }
                    return ArchiveReport(name: name, entries: files.count, bytes: files.reduce(0) { $0 + $1.size },
                                         problems: reports.filter { $0.outcome == .damaged || $0.outcome == .failed }, error: nil)
                }
                out.append(report)
            } catch let e as ArchiveError where e.isPasswordProblem && archives.count == 1 {
                throw e
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                out.append(ArchiveReport(name: name, entries: 0, bytes: 0, problems: [], error: error.localizedDescription))
            }
        }
        return out
    }
}
