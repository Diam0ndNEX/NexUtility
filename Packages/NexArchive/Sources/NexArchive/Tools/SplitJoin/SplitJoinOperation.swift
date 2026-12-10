import Foundation
import NexCore

/// Splits any file into numbered parts (.001, .002...), or joins such parts back into one file.
public struct SplitJoinOperation: ToolOperation {
    public enum Mode: String, Codable, CaseIterable, Sendable, Identifiable {
        case split, join
        public var id: String { rawValue }
        public var title: String { self == .split ? "Split" : "Join" }
    }

    public struct Options: Codable, Sendable, Equatable {
        public var mode: Mode = .split
        /// Bytes per part.
        public var partSize: UInt64 = 25_000_000
        public init() {}
    }

    /// Split: the one file. Join: the parts (any order; sorted by number).
    public let files: [URL]
    public var toolID: String { SplitJoinTool.id }

    public init(files: [URL]) { self.files = files }

    public func run(options: Options, context: JobContext) async throws -> [URL] {
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try FileAccess.accessing(files) {
                for f in files { try FileAccess.prepareForReading(f) }
                return options.mode == .split ? try split(options, context, flag) : try join(context, flag)
            }
        } onCancel: { flag.cancel() }
    }

    private func split(_ options: Options, _ context: JobContext, _ cancel: CancelFlag) throws -> [URL] {
        guard files.count == 1, let file = files.first else { throw JobFailure("Choose one file to split.") }
        guard options.partSize >= 1024 else { throw JobFailure("Parts must be at least 1 KB.") }
        let size = CreateOperation.size(of: file)
        guard size > options.partSize else { throw JobFailure("The file is already smaller than one part.") }
        let work = context.workspace.appendingPathComponent("parts", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try DiskSpace.ensure(size, at: work)
        let parts = try ArchiveEngine.split(file, into: work, partSize: options.partSize, progress: { done, total, _ in
            context.report(total > 0 ? Double(done) / Double(total) : nil, "Splitting")
        }, cancel: cancel)
        let folder = NexPaths.uniqueURL(in: NexPaths.defaultOutputFolder, fileName: "\(file.lastPathComponent) parts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try parts.map { try context.commit($0, to: folder) }
    }

    private func join(_ context: JobContext, _ cancel: CancelFlag) throws -> [URL] {
        guard files.count >= 2 else { throw JobFailure("Choose every part (two or more files).") }
        let ordered = Self.order(files)
        let missing = ArchiveFiles.missingParts(ordered)
        if !missing.isEmpty { throw JobFailure("Part \(missing.map(String.init).joined(separator: ", ")) is missing.") }
        let total = ordered.reduce(UInt64(0)) { $0 + CreateOperation.size(of: $1) }
        try DiskSpace.ensure(total, at: context.workspace)
        let name = Self.joinedName(ordered[0])
        let out = context.workspace.appendingPathComponent(name)
        try ArchiveEngine.join(ordered, into: out, progress: { done, t, _ in
            context.report(t > 0 ? Double(done) / Double(t) : nil, "Joining")
        }, cancel: cancel)
        return [try context.commit(out, to: NexPaths.defaultOutputFolder)]
    }

    /// Parts sorted by their number (".001" < ".002"; split zips ".z01"... then ".zip").
    static func order(_ files: [URL]) -> [URL] {
        let names = files.map(\.lastPathComponent)
        let grouped = ArchiveFiles.volumes(for: names[0], among: names)
        if grouped.count == files.count {
            let byName = Dictionary(files.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
            return grouped.compactMap { byName[$0] }
        }
        return files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// "Movie.mkv.001" → "Movie.mkv"; "Backup.z01" → "Backup.zip"; anything else gets " joined".
    static func joinedName(_ first: URL) -> String {
        let ext = first.pathExtension.lowercased()
        let stem = first.deletingPathExtension().lastPathComponent
        if ext.count == 3, ext.allSatisfy(\.isNumber) { return stem }
        if ext.count == 3, ext.first == "z", ext.dropFirst().allSatisfy(\.isNumber) { return stem + ".zip" }
        return first.lastPathComponent + " joined"
    }
}

/// Rebuilds a damaged zip from its local headers.
public struct RepairOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable { public init() {} }

    public struct Output: Sendable {
        public let file: URL
        public let reports: [EntryReport]
        public var saved: Int { reports.filter { $0.outcome == .ok }.count }
        public var lost: [EntryReport] { reports.filter { $0.outcome != .ok } }
    }

    public let file: URL
    public let password: String?
    public var toolID: String { RepairTool.id }

    public init(file: URL, password: String? = nil) { self.file = file; self.password = password }

    public func run(options: Options, context: JobContext) async throws -> Output {
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try FileAccess.accessing([file]) {
                try FileAccess.prepareForReading(file)
                let name = file.deletingPathExtension().lastPathComponent + " (repaired).zip"
                let out = context.workspace.appendingPathComponent(name)
                let (reports, _) = try ArchiveEngine.repairZip(file, to: out, password: password, progress: { done, total, current in
                    context.report(total > 0 ? Double(done) / Double(total) : nil, current)
                }, cancel: flag)
                guard reports.contains(where: { $0.outcome == .ok }) else {
                    throw JobFailure("Nothing could be recovered from this file.")
                }
                return Output(file: try context.commit(out, to: NexPaths.defaultOutputFolder), reports: reports)
            }
        } onCancel: { flag.cancel() }
    }
}

/// Converts an archive to another format (extract to a private folder, then create).
public struct ConvertOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var create = CreateOperation.Options()
        public var encoding: NameEncoding = .auto
        public var deleteOriginal = false
        public init() { create.format = .sevenZip }
    }

    public let archives: [[URL]]
    /// Password of the source archive.
    public let password: String?
    /// Password for the new archive (zip and 7z).
    public let newPassword: String?
    public var toolID: String { ConvertTool.id }

    public init(archives: [[URL]], password: String? = nil, newPassword: String? = nil) {
        self.archives = archives
        self.password = password
        self.newPassword = newPassword
    }

    public func run(options: Options, context: JobContext) async throws -> CreateResult {
        guard !archives.isEmpty else { throw JobFailure("Choose an archive.") }
        if !(newPassword ?? "").isEmpty, !options.create.format.supportsPassword {
            throw JobFailure("\(options.create.format.title) can't be encrypted. Use ZIP or 7z for a password.")
        }
        var total = CreateResult()
        for (i, volumes) in archives.enumerated() {
            try context.checkCancellation()
            guard let first = volumes.first else { continue }
            let work = context.workspace.appendingPathComponent("c\(i)", isDirectory: true)
            let unpacked = work.appendingPathComponent(ArchiveFiles.baseName(first), isDirectory: true)
            try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
            let flag = CancelFlag()
            try await withTaskCancellationHandler {
                try FileAccess.accessing(volumes) {
                    for v in volumes { try FileAccess.prepareForReading(v) }
                    var x = ExtractOperation.Options()
                    x.encoding = options.encoding
                    x.keepSymlinks = false
                    _ = try ExtractOperation.extractOne(volumes, password: password, encoding: options.encoding, indices: nil,
                                                        into: unpacked, options: x, depth: 99, progress: { d, t, _ in
                        context.report((Double(i) + (t > 0 ? Double(d) / Double(t) : 0) * 0.5) / Double(archives.count), "Unpacking \(first.lastPathComponent)")
                    }, cancel: flag)
                }
            } onCancel: { flag.cancel() }

            // Single wrapping folder inside? Archive its contents, not the folder we made.
            let top = (try? FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)) ?? []
            var sources = top
            if options.create.format.isSingleFile {
                let files = top.filter { !((try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false) }
                guard top.count == 1, files.count == 1 else {
                    throw JobFailure("\(first.lastPathComponent) holds more than one file; \(options.create.format.title) can hold only one.")
                }
            } else if top.count != 1 {
                sources = [unpacked]
            }
            if sources.isEmpty { throw JobFailure("\(first.lastPathComponent) is empty.") }
            var create = options.create
            if create.name.isEmpty || archives.count > 1 { create.name = ArchiveFiles.baseName(first) }
            if options.create.format.isSingleFile { create.name = sources[0].lastPathComponent }
            let destFolder: URL? = create.destination == .nextToSources ? first.deletingLastPathComponent() : nil
            let op = CreateOperation(sources: sources, password: newPassword, folder: destFolder)
            let sub = JobContext(workspace: work.appendingPathComponent("out", isDirectory: true)) { p in
                context.report((Double(i) + 0.5 + (p.fraction ?? 0) * 0.5) / Double(archives.count), "Packing \(create.name)")
            }
            try FileManager.default.createDirectory(at: sub.workspace, withIntermediateDirectories: true)
            create.destination = .outputFolder
            let r = try await op.run(options: create, context: sub)
            total.files += r.files
            total.inputBytes += volumes.reduce(UInt64(0)) { $0 + CreateOperation.size(of: $1) }
            total.outputBytes += r.outputBytes
            total.itemCount += r.itemCount
            total.notes += r.notes
            if options.deleteOriginal {
                FileAccess.accessing(volumes) { for v in volumes { try? FileManager.default.removeItem(at: v) } }
            }
            try? FileManager.default.removeItem(at: work)
        }
        return total
    }
}
