import Foundation
import NexCore

/// Ready-made settings for common jobs.
public enum CreatePreset: String, Codable, CaseIterable, Sendable, Identifiable {
    case shareSafeZip, smallest, encrypted7z, linuxTarball
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .shareSafeZip: "Share-safe ZIP"
        case .smallest: "Smallest"
        case .encrypted7z: "Encrypted 7z"
        case .linuxTarball: "Linux Tarball"
        }
    }
    public var subtitle: String {
        switch self {
        case .shareSafeZip: "ZIP that opens everywhere, without Mac and hidden files"
        case .smallest: "7z, maximum compression, solid"
        case .encrypted7z: "7z with AES-256 and hidden file names (needs a password)"
        case .linuxTarball: "tar.gz keeping dates, for servers and Linux"
        }
    }

    public func apply(to o: inout CreateOperation.Options) {
        switch self {
        case .shareSafeZip:
            o.format = .zip; o.level = 6; o.excludeJunk = true; o.keepDates = true; o.zipEncryption = .aes256
        case .smallest:
            o.format = .sevenZip; o.level = 9; o.solid = true; o.excludeJunk = true
        case .encrypted7z:
            o.format = .sevenZip; o.level = 6; o.solid = true; o.encryptNames = true; o.excludeJunk = true
        case .linuxTarball:
            o.format = .tarGz; o.level = 6; o.keepDates = true; o.excludeJunk = true
        }
    }

    public var needsPassword: Bool { self == .encrypted7z }
}

public enum CreateDestination: String, Codable, CaseIterable, Sendable, Identifiable {
    case outputFolder, nextToSources
    public var id: String { rawValue }
    public var title: String { self == .outputFolder ? "NexUtility Output" : "Next to the Originals" }
}

/// Split sizes offered in the UI (bytes; 0 = no split).
public struct SplitSize: Identifiable, Hashable, Sendable {
    public let title: String
    public let bytes: UInt64
    public var id: UInt64 { bytes }
    public static let presets: [SplitSize] = [
        SplitSize(title: "Don't Split", bytes: 0), SplitSize(title: "10 MB", bytes: 10_000_000),
        SplitSize(title: "25 MB (email)", bytes: 25_000_000), SplitSize(title: "100 MB", bytes: 100_000_000),
        SplitSize(title: "700 MB (CD)", bytes: 700_000_000), SplitSize(title: "1 GB", bytes: 1_000_000_000),
        SplitSize(title: "2 GB", bytes: 2_000_000_000), SplitSize(title: "4 GB (FAT32)", bytes: 4_000_000_000),
    ]
}

public struct CreateResult: Sendable {
    public var files: [URL] = []
    public var inputBytes: UInt64 = 0
    public var outputBytes: UInt64 = 0
    public var itemCount = 0
    public var notes: [String] = []
    /// Output size / input size (nil when the input was empty).
    public var ratio: Double? { inputBytes > 0 ? Double(outputBytes) / Double(inputBytes) : nil }
}

/// Creates an archive from files and folders.
public struct CreateOperation: ToolOperation {
    public struct Options: Codable, Sendable, Equatable {
        public var format: ArchiveFormat = .zip
        public var level = 6
        public var zipEncryption: ZipEncryption = .aes256
        public var encryptNames = true
        public var solid = true
        public var keepDates = true
        /// Leave out .DS_Store, __MACOSX, ._ files, Thumbs.db, desktop.ini.
        public var excludeJunk = true
        public var includeHidden = false
        public var splitSize: UInt64 = 0
        /// "" = from the first source.
        public var name = ""
        public var destination: CreateDestination = .outputFolder
        public init() {}
    }

    public let sources: [URL]
    /// Not in Options so it never lands in History or presets.
    public let password: String?
    /// Overrides the destination (Files tab "Compress").
    public let folder: URL?
    public var toolID: String { CreateTool.id }

    public init(sources: [URL], password: String? = nil, folder: URL? = nil) {
        self.sources = sources
        self.password = password
        self.folder = folder
    }

    public func run(options: Options, context: JobContext) async throws -> CreateResult {
        guard !sources.isEmpty else { throw JobFailure("Choose files or folders to compress.") }
        if !(password ?? "").isEmpty, !options.format.supportsPassword {
            throw JobFailure("\(options.format.title) can't be encrypted. Use ZIP or 7z for a password.")
        }
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try FileAccess.accessing(sources) { try create(options: options, context: context, cancel: flag) }
        } onCancel: { flag.cancel() }
    }

    private func create(options: Options, context: JobContext, cancel: CancelFlag) throws -> CreateResult {
        var result = CreateResult()
        for s in sources { try FileAccess.prepareForReading(s) }
        let (items, bytes) = try Self.collectItems(sources, excludeJunk: options.excludeJunk, includeHidden: options.includeHidden)
        guard !items.isEmpty else { throw JobFailure("Nothing to compress: the folders are empty or only hold hidden files.") }
        if options.format.isSingleFile {
            let files = items.filter { !$0.isFolder }
            guard files.count == 1, items.count == 1 else {
                throw JobFailure("\(options.format.title) holds a single file. Pick one file, or use TAR.\(options.format.fileExtension.uppercased()) for several.")
            }
        }
        result.inputBytes = bytes
        result.itemCount = items.filter { !$0.isFolder }.count
        try DiskSpace.ensure(bytes, at: context.workspace)

        let fileName = Self.outputName(for: sources, options: options)
        let out = context.workspace.appendingPathComponent(fileName)
        var s = EngineCreateSettings()
        s.format = options.format
        s.level = options.level
        s.password = password
        s.zipEncryption = options.zipEncryption
        s.encryptNames = options.encryptNames
        s.solid = options.solid
        s.keepDates = options.keepDates
        let split7z = options.format == .sevenZip && options.splitSize > 0
        if split7z { s.volumeSize = options.splitSize }
        let total = max(bytes, 1)
        let progress: ArchiveProgress = { done, _, current in
            context.report(Double(done) / Double(total) * (options.splitSize > 0 && !split7z ? 0.9 : 1), current)
        }
        try ArchiveEngine.create(out, items: items, settings: s, progress: progress, cancel: cancel)
        try context.checkCancellation()

        var produced: [URL]
        if split7z {
            produced = ((try? FileManager.default.contentsOfDirectory(at: context.workspace, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix(fileName + ".") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            if produced.isEmpty, FileManager.default.fileExists(atPath: out.path) { produced = [out] }
        } else if options.splitSize > 0, Self.size(of: out) > options.splitSize {
            let partsDir = context.workspace.appendingPathComponent("parts", isDirectory: true)
            try FileManager.default.createDirectory(at: partsDir, withIntermediateDirectories: true)
            produced = try ArchiveEngine.split(out, into: partsDir, partSize: options.splitSize, cancel: cancel)
            try? FileManager.default.removeItem(at: out)
            result.notes.append("Split into \(produced.count) parts. Join them with Split and Join, or open the .001 part in NexUtility or 7-Zip.")
        } else {
            produced = [out]
        }

        let dest = folder ?? (options.destination == .nextToSources ? sources[0].deletingLastPathComponent() : NexPaths.defaultOutputFolder)
        for f in produced {
            result.outputBytes += Self.size(of: f)
            do {
                result.files.append(try context.commit(f, to: dest))
            } catch where folder == nil && options.destination == .nextToSources {
                result.files.append(try context.commit(f, to: NexPaths.defaultOutputFolder))
                result.notes.append("Saved to NexUtility Output: the original folder isn't writable.")
            }
        }
        return result
    }

    static func size(of url: URL) -> UInt64 {
        let n = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        return n?.uint64Value ?? 0
    }

    /// "Photos.zip" for one source, "Archive.zip" for several, "Report.pdf.gz" for single-file formats.
    static func outputName(for sources: [URL], options: Options) -> String {
        let ext = options.format.fileExtension
        var base = options.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.hasSuffix("." + ext) { base = String(base.dropLast(ext.count + 1)) }
        if base.isEmpty || !FileOps.isValidName(base) {
            if sources.count == 1 {
                let s = sources[0]
                let isDir = (try? s.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                base = options.format.isSingleFile || isDir ? s.lastPathComponent : s.deletingPathExtension().lastPathComponent
            } else {
                base = "Archive"
            }
        }
        return "\(base).\(ext)"
    }

    static let junkNames: Set<String> = [".DS_Store", "__MACOSX", "Thumbs.db", "desktop.ini", ".Spotlight-V100", ".Trashes", ".fseventsd"]

    static func isJunk(_ name: String) -> Bool { junkNames.contains(name) || name.hasPrefix("._") }

    /// Expands sources into every file and folder (paths inside the archive relative to each source's parent).
    /// Symlinks are skipped. Returns the items and the total file size.
    static func collectItems(_ sources: [URL], excludeJunk: Bool, includeHidden: Bool) throws -> ([CreateItem], UInt64) {
        let fm = FileManager.default
        var items: [CreateItem] = []
        var bytes: UInt64 = 0
        var usedTop = Set<String>()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey]
        for source in sources {
            let v = try source.resourceValues(forKeys: Set(keys))
            if v.isSymbolicLink == true { continue }
            // Two sources with the same name: second becomes "Name 2".
            var top = source.lastPathComponent
            if usedTop.contains(top) {
                let ext = (top as NSString).pathExtension, stem = (top as NSString).deletingPathExtension
                var n = 2
                while usedTop.contains(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)") { n += 1 }
                top = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            }
            usedTop.insert(top)
            if v.isDirectory == true {
                items.append(CreateItem(source: source, name: top, isFolder: true))
                var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
                if !includeHidden { options.insert(.skipsHiddenFiles) }
                guard let e = fm.enumerator(at: source, includingPropertiesForKeys: keys, options: options) else { continue }
                let rootCount = source.standardizedFileURL.pathComponents.count
                for case let url as URL in e {
                    let name = url.lastPathComponent
                    if excludeJunk, isJunk(name) {
                        e.skipDescendants()
                        continue
                    }
                    let rv = try? url.resourceValues(forKeys: Set(keys))
                    if rv?.isSymbolicLink == true { continue }
                    let rel = url.standardizedFileURL.pathComponents.dropFirst(rootCount).joined(separator: "/")
                    guard !rel.isEmpty else { continue }
                    if rv?.isDirectory == true {
                        items.append(CreateItem(source: url, name: top + "/" + rel, isFolder: true))
                    } else if rv?.isRegularFile == true {
                        items.append(CreateItem(source: url, name: top + "/" + rel, isFolder: false))
                        bytes += UInt64(rv?.fileSize ?? 0)
                    }
                }
            } else {
                if excludeJunk, isJunk(source.lastPathComponent) { continue }
                items.append(CreateItem(source: source, name: top, isFolder: false))
                bytes += UInt64(v.fileSize ?? 0)
            }
        }
        return (items, bytes)
    }
}
