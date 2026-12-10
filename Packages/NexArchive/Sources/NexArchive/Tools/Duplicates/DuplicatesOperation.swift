import Foundation
import CryptoKit
import NexCore

/// Finds files with identical content: same size, then same first 64 KB, then same SHA-256.
public struct DuplicatesOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        /// Ignore files smaller than this (bytes).
        public var minimumSize: Int64 = 1
        public init() {}
    }

    public struct Group: Sendable, Identifiable, Hashable {
        public var id: String { hash }
        public let hash: String
        public let size: Int64
        /// Oldest first (the one to keep by default).
        public let files: [FolderScan.File]
        public var wasted: Int64 { size * Int64(files.count - 1) }
    }

    public let folders: [URL]
    public var toolID: String { DuplicatesTool.id }
    public init(folders: [URL]) { self.folders = folders }

    public func run(options: Options, context: JobContext) async throws -> [Group] {
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try FileAccess.accessing(folders) { try find(options, context, flag) }
        } onCancel: { flag.cancel() }
    }

    private func find(_ options: Options, _ context: JobContext, _ cancel: CancelFlag) throws -> [Group] {
        var all: [FolderScan.File] = []
        var seen = Set<String>()
        for f in folders {
            context.report(nil, "Scanning \(f.lastPathComponent)")
            for file in try FolderScan.files(in: f, cancel: cancel) where seen.insert(file.url.standardizedFileURL.path).inserted {
                all.append(file)
            }
        }
        let bySize = Dictionary(grouping: all.filter { $0.size >= max(options.minimumSize, 1) }, by: \.size).filter { $0.value.count > 1 }
        let candidates = bySize.values.reduce(0) { $0 + $1.count }
        var done = 0
        var groups: [Group] = []
        for (size, files) in bySize {
            // Quick pass on the first 64 KB, then full hashes for what still matches.
            var byHead: [String: [FolderScan.File]] = [:]
            for file in files {
                if cancel.isCancelled { throw CancellationError() }
                if let h = try? Self.hash(file.url, limit: 65_536) { byHead[h, default: []].append(file) }
            }
            for (_, same) in byHead where same.count > 1 {
                var byFull: [String: [FolderScan.File]] = [:]
                for file in same {
                    if cancel.isCancelled { throw CancellationError() }
                    let h = size <= 65_536 ? (try? Self.hash(file.url, limit: 65_536)) : (try? Self.hash(file.url, limit: nil))
                    if let h { byFull[h, default: []].append(file) }
                    done += 1
                    context.report(candidates > 0 ? Double(done) / Double(candidates) : nil, file.url.lastPathComponent)
                }
                for (h, dupes) in byFull where dupes.count > 1 {
                    groups.append(Group(hash: h, size: size, files: dupes.sorted { $0.modified < $1.modified }))
                }
            }
        }
        return groups.sorted { $0.wasted > $1.wasted }
    }

    static func hash(_ url: URL, limit: Int?) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var h = SHA256()
        var read = 0
        while true {
            let want = limit.map { min(1 << 20, $0 - read) } ?? (1 << 20)
            if want <= 0 { break }
            let chunk = try autoreleasepool { try handle.read(upToCount: want) } ?? Data()
            if chunk.isEmpty { break }
            h.update(data: chunk)
            read += chunk.count
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Lists the biggest files under folders.
public struct LargeFilesOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var minimumSize: Int64 = 50_000_000
        public var limit = 200
        public init() {}
    }

    public let folders: [URL]
    public var toolID: String { LargeFilesTool.id }
    public init(folders: [URL]) { self.folders = folders }

    public func run(options: Options, context: JobContext) async throws -> [FolderScan.File] {
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try FileAccess.accessing(folders) {
                var all: [FolderScan.File] = []
                for f in folders {
                    context.report(nil, "Scanning \(f.lastPathComponent)")
                    all += try FolderScan.files(in: f, cancel: flag)
                }
                return Array(all.filter { $0.size >= options.minimumSize }.sorted { $0.size > $1.size }.prefix(options.limit))
            }
        } onCancel: { flag.cancel() }
    }
}

/// Space used per kind of file in a folder, plus the device's free space.
public struct StorageStats: Sendable {
    public struct Slice: Sendable, Identifiable {
        public var id: String { kind.rawValue }
        public let kind: FolderScan.FileKind
        public let bytes: Int64
        public let count: Int
    }
    public let folder: URL
    public let slices: [Slice]
    public let total: Int64
    public let fileCount: Int
    public let largest: [FolderScan.File]
    public let deviceFree: Int64?
    public let deviceTotal: Int64?

    public static func scan(_ folder: URL, cancel: CancelFlag? = nil) throws -> StorageStats {
        let files = try FolderScan.files(in: folder, cancel: cancel)
        let grouped = Dictionary(grouping: files, by: \.kind)
        let slices = FolderScan.FileKind.allCases.compactMap { k -> Slice? in
            guard let fs = grouped[k], !fs.isEmpty else { return nil }
            return Slice(kind: k, bytes: fs.reduce(0) { $0 + $1.size }, count: fs.count)
        }.sorted { $0.bytes > $1.bytes }
        return StorageStats(folder: folder, slices: slices, total: files.reduce(0) { $0 + $1.size }, fileCount: files.count,
                            largest: Array(files.sorted { $0.size > $1.size }.prefix(10)),
                            deviceFree: DiskSpace.available(at: folder), deviceTotal: DiskSpace.total(at: folder))
    }
}
