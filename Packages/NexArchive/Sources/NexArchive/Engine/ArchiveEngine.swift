import Foundation
import CNexArc
import NexCore

// Swift face of the C engine (Sources/CNexArc). Everything here is synchronous and runs on the caller's
// thread; operations call it from a job and cancel through `CancelFlag`.

/// What went wrong, in words the user understands.
public enum ArchiveError: LocalizedError, Equatable, Sendable {
    case needsPassword
    case wrongPassword
    case cancelled
    case unsupported(String)
    case damaged(String)
    case missingVolume(String)
    case limit(String)
    case io(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .needsPassword: "This archive is encrypted. Enter its password."
        case .wrongPassword: "Wrong password."
        case .cancelled: "Cancelled"
        case .unsupported(let m): m.isEmpty ? "This file isn't an archive NexUtility can open." : m
        case .damaged(let m): m.isEmpty ? "The archive is damaged." : m
        case .missingVolume(let m): m.isEmpty ? "A part of this multi-part archive is missing." : m
        case .limit(let m): m.isEmpty ? "Stopped: the archive expands far beyond its size (possible zip bomb)." : m
        case .io(let m): m.isEmpty ? "A file couldn't be read or written." : m
        case .failed(let m): m.isEmpty ? "The archive couldn't be processed." : m
        }
    }

    /// True for the two errors that the password prompt handles.
    public var isPasswordProblem: Bool { self == .needsPassword || self == .wrongPassword }
}

/// One file or folder inside an archive.
public struct ArchiveEntry: Identifiable, Hashable, Sendable {
    public let index: Int
    public let path: String
    public let size: UInt64
    public let packed: UInt64
    public let modified: Date?
    public let crc: UInt32?
    public let isFolder: Bool
    public let isSymlink: Bool
    public let isHardlink: Bool
    public let isEncrypted: Bool
    public let linkTarget: String?

    public var id: Int { index }

    public init(index: Int, path: String, size: UInt64, packed: UInt64 = 0, modified: Date? = nil, crc: UInt32? = nil,
                isFolder: Bool = false, isSymlink: Bool = false, isHardlink: Bool = false, isEncrypted: Bool = false,
                linkTarget: String? = nil) {
        self.index = index
        self.path = path
        self.size = size
        self.packed = packed
        self.modified = modified
        self.crc = crc
        self.isFolder = isFolder
        self.isSymlink = isSymlink
        self.isHardlink = isHardlink
        self.isEncrypted = isEncrypted
        self.linkTarget = linkTarget
    }

    /// Path without a trailing slash, '/' separated.
    public var cleanPath: String {
        var p = path.replacingOccurrences(of: "\\", with: "/")
        while p.hasSuffix("/") { p.removeLast() }
        while p.hasPrefix("./") { p.removeFirst(2) }
        return p
    }

    public var name: String { cleanPath.split(separator: "/").last.map(String.init) ?? cleanPath }
}

/// What happened to one entry while extracting or testing.
public struct EntryReport: Sendable, Hashable {
    public enum Outcome: Int, Sendable {
        case ok, skippedExists, blockedPath, skippedLink, damaged, failed
        public var isProblem: Bool { self == .blockedPath || self == .damaged || self == .failed }
        public var title: String {
            switch self {
            case .ok: "OK"
            case .skippedExists: "Skipped (already exists)"
            case .blockedPath: "Blocked unsafe path"
            case .skippedLink: "Link skipped"
            case .damaged: "Damaged"
            case .failed: "Failed"
            }
        }
    }
    public let index: Int
    public let path: String
    public let outcome: Outcome
    public let output: URL?
    public let message: String?
}

/// Set from any thread to stop the running engine call at its next progress check.
public final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    public init() {}
    public func cancel() { lock.lock(); value = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Progress in bytes: done, total (0 = unknown), the current entry.
public typealias ArchiveProgress = @Sendable (_ done: UInt64, _ total: UInt64, _ current: String) -> Void

public enum ExistingFiles: String, Codable, CaseIterable, Sendable, Identifiable {
    case keepBoth, replace, skip
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .keepBoth: "Keep Both"
        case .replace: "Replace"
        case .skip: "Skip"
        }
    }
}

/// Engine-level extract settings (the operation adds folders, nesting and clean-up on top).
public struct EngineExtractSettings: Sendable {
    public var existing: ExistingFiles = .keepBoth
    public var flatten = false
    public var keepSymlinks = false
    public var keepDates = true
    /// 0 = no limit.
    public var maxTotalBytes: UInt64 = 0
    /// Written bytes / archive size (checked after 64 MB). 0 = no limit.
    public var maxRatio: UInt32 = 0
    /// nil = every entry.
    public var indices: [Int]?
    public var stripPrefix: String?
    public init() {}
}

/// Formats NexUtility can write.
public enum ArchiveFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case zip, sevenZip = "7z", tar, tarGz = "tar.gz", tarBz2 = "tar.bz2", tarXz = "tar.xz", tarZst = "tar.zst",
         tarLz4 = "tar.lz4", gz, bz2, xz, zst, lz4, iso

    public var id: String { rawValue }
    public var fileExtension: String { rawValue }
    public var title: String {
        switch self {
        case .zip: "ZIP"
        case .sevenZip: "7z"
        case .tar: "TAR"
        case .tarGz: "TAR.GZ"
        case .tarBz2: "TAR.BZ2"
        case .tarXz: "TAR.XZ"
        case .tarZst: "TAR.ZST"
        case .tarLz4: "TAR.LZ4"
        case .gz: "GZ (one file)"
        case .bz2: "BZ2 (one file)"
        case .xz: "XZ (one file)"
        case .zst: "ZST (one file)"
        case .lz4: "LZ4 (one file)"
        case .iso: "ISO image"
        }
    }
    /// Compresses one file only (no folder structure).
    public var isSingleFile: Bool { [.gz, .bz2, .xz, .zst, .lz4].contains(self) }
    public var supportsPassword: Bool { self == .zip || self == .sevenZip }
    public var supportsLevel: Bool { ![.tar, .iso].contains(self) }
    /// Formats offered in the main picker (single-file formats only show when one file is chosen).
    public static let multiFile: [ArchiveFormat] = [.zip, .sevenZip, .tarGz, .tarXz, .tarZst, .tarBz2, .tarLz4, .tar, .iso]

    var cValue: nexarc_format {
        switch self {
        case .zip: NEXARC_FORMAT_ZIP
        case .sevenZip: NEXARC_FORMAT_7Z
        case .tar: NEXARC_FORMAT_TAR
        case .tarGz: NEXARC_FORMAT_TAR_GZ
        case .tarBz2: NEXARC_FORMAT_TAR_BZ2
        case .tarXz: NEXARC_FORMAT_TAR_XZ
        case .tarZst: NEXARC_FORMAT_TAR_ZST
        case .tarLz4: NEXARC_FORMAT_TAR_LZ4
        case .gz: NEXARC_FORMAT_GZ
        case .bz2: NEXARC_FORMAT_BZ2
        case .xz: NEXARC_FORMAT_XZ
        case .zst: NEXARC_FORMAT_ZST
        case .lz4: NEXARC_FORMAT_LZ4
        case .iso: NEXARC_FORMAT_ISO
        }
    }
}

public enum ZipEncryption: String, Codable, CaseIterable, Sendable, Identifiable {
    case aes256, zipCrypto
    public var id: String { rawValue }
    public var title: String { self == .aes256 ? "AES-256" : "ZipCrypto (old, weak)" }
}

/// One thing to put in a new archive: a file or an (empty) folder, and its path inside the archive.
public struct CreateItem: Sendable, Hashable {
    public let source: URL
    public let name: String
    public let isFolder: Bool
    public init(source: URL, name: String, isFolder: Bool) { self.source = source; self.name = name; self.isFolder = isFolder }
}

public struct EngineCreateSettings: Sendable {
    public var format: ArchiveFormat = .zip
    public var level = 6
    public var password: String?
    public var zipEncryption: ZipEncryption = .aes256
    public var encryptNames = false
    public var solid = true
    public var threads = 0
    public var keepDates = true
    /// 7z only (other formats are split afterwards).
    public var volumeSize: UInt64 = 0
    public init() {}
}

/// Calls into CNexArc.
public enum ArchiveEngine {
    // MARK: Listing and extracting

    public static func list(_ volumes: [URL], password: String? = nil, charset: String? = nil,
                            cancel: CancelFlag? = nil) throws -> [ArchiveEntry] {
        let bridge = Bridge(cancel: cancel, progress: nil)
        bridge.collectEntries = true
        let strings = CStrings()
        var open = makeOpen(password: password, charset: charset, strings: strings)
        let status = withVolumes(volumes) { vols, count in
            bridge.withCallbacks { cb in
                withMessage { msg, size in nexarc_list(vols, count, &open, cb, msg, size) }
            }
        }
        withExtendedLifetime(strings) {}
        try check(status.0, status.1, allowPartial: true)
        return bridge.entries
    }

    /// Extracts into `destination` (must exist), or tests when `destination` is nil.
    /// Returns every entry's report. Throws for errors that stop the whole archive.
    public static func extract(_ volumes: [URL], password: String? = nil, charset: String? = nil, to destination: URL?,
                               settings: EngineExtractSettings = EngineExtractSettings(), progress: ArchiveProgress? = nil,
                               cancel: CancelFlag? = nil) throws -> (reports: [EntryReport], partial: Bool) {
        let bridge = Bridge(cancel: cancel, progress: progress)
        let strings = CStrings()
        var open = makeOpen(password: password, charset: charset, strings: strings)
        var x = nexarc_extract_options()
        switch settings.existing {
        case .skip: x.existing = NEXARC_EXISTING_SKIP
        case .replace: x.existing = NEXARC_EXISTING_REPLACE
        case .keepBoth: x.existing = NEXARC_EXISTING_KEEP_BOTH
        }
        x.flatten = settings.flatten ? 1 : 0
        x.keep_symlinks = settings.keepSymlinks ? 1 : 0
        x.keep_dates = settings.keepDates ? 1 : 0
        x.max_total_bytes = settings.maxTotalBytes
        x.max_ratio = settings.maxRatio
        x.strip_prefix = strings.get(settings.stripPrefix)
        var indexBuffer: UnsafeMutablePointer<Int32>?
        if let indices = settings.indices {
            let sorted = Array(Set(indices)).sorted()
            let buf = UnsafeMutablePointer<Int32>.allocate(capacity: max(sorted.count, 1))
            for (i, v) in sorted.enumerated() { buf[i] = Int32(v) }
            indexBuffer = buf
            x.indices = UnsafePointer(buf)
            x.index_count = Int32(sorted.count)
        }
        defer { indexBuffer?.deallocate() }
        let dest = strings.get(destination?.path)
        let status = withVolumes(volumes) { vols, count in
            bridge.withCallbacks { cb in
                withMessage { msg, size in nexarc_extract(vols, count, &open, dest, &x, cb, msg, size) }
            }
        }
        withExtendedLifetime(strings) {}
        try check(status.0, status.1, allowPartial: true)
        return (bridge.reports, status.0 == NEXARC_PARTIAL)
    }

    // MARK: Creating

    public static func create(_ output: URL, items: [CreateItem], settings: EngineCreateSettings,
                              progress: ArchiveProgress? = nil, cancel: CancelFlag? = nil) throws {
        let bridge = Bridge(cancel: cancel, progress: progress)
        let strings = CStrings()
        var cItems = items.map { item -> nexarc_item in
            var c = nexarc_item()
            c.source = strings.get(item.source.path)
            c.name = strings.get(item.name)
            c.is_dir = item.isFolder ? 1 : 0
            return c
        }
        var o = nexarc_create_options()
        o.format = settings.format.cValue
        o.level = Int32(max(0, min(9, settings.level)))
        let pw = (settings.password?.isEmpty ?? true) ? nil : settings.password
        o.password = strings.get(pw)
        o.zip_encryption = settings.zipEncryption == .aes256 ? NEXARC_ENCRYPT_AES256 : NEXARC_ENCRYPT_ZIPCRYPTO
        o.encrypt_names = settings.encryptNames ? 1 : 0
        o.solid = settings.solid ? 1 : 0
        o.threads = Int32(settings.threads)
        o.keep_dates = settings.keepDates ? 1 : 0
        o.volume_size = settings.volumeSize
        let out = strings.get(output.path)
        let count = Int32(cItems.count)
        let status = cItems.withUnsafeMutableBufferPointer { buf in
            bridge.withCallbacks { cb in
                withMessage { msg, size in nexarc_create(out, buf.baseAddress, count, &o, cb, msg, size) }
            }
        }
        withExtendedLifetime(strings) {}
        try check(status.0, status.1, allowPartial: false)
    }

    // MARK: Split, join, repair

    /// Splits `file` into "<name>.001", ".002"... inside `folder`. Returns the parts in order.
    public static func split(_ file: URL, into folder: URL, partSize: UInt64, progress: ArchiveProgress? = nil,
                             cancel: CancelFlag? = nil) throws -> [URL] {
        let bridge = Bridge(cancel: cancel, progress: progress)
        var parts: Int32 = 0
        let status = bridge.withCallbacks { cb in
            withMessage { msg, size in nexarc_split(file.path, folder.path, partSize, &parts, cb, msg, size) }
        }
        try check(status.0, status.1, allowPartial: false)
        return (0..<Int(parts)).map { folder.appendingPathComponent(file.lastPathComponent + String(format: ".%03d", $0 + 1)) }
    }

    public static func join(_ parts: [URL], into output: URL, progress: ArchiveProgress? = nil, cancel: CancelFlag? = nil) throws {
        let bridge = Bridge(cancel: cancel, progress: progress)
        let status = withVolumes(parts) { vols, count in
            bridge.withCallbacks { cb in
                withMessage { msg, size in nexarc_join(vols, count, output.path, cb, msg, size) }
            }
        }
        try check(status.0, status.1, allowPartial: false)
    }

    /// Rebuilds a damaged zip into `output`. Returns the per-entry reports and whether anything was lost.
    public static func repairZip(_ input: URL, to output: URL, password: String? = nil, progress: ArchiveProgress? = nil,
                                 cancel: CancelFlag? = nil) throws -> (reports: [EntryReport], partial: Bool) {
        let bridge = Bridge(cancel: cancel, progress: progress)
        let strings = CStrings()
        let pw = strings.get((password?.isEmpty ?? true) ? nil : password)
        let status = bridge.withCallbacks { cb in
            withMessage { msg, size in nexarc_repair_zip(input.path, output.path, pw, cb, msg, size) }
        }
        withExtendedLifetime(strings) {}
        try check(status.0, status.1, allowPartial: true)
        return (bridge.reports, status.0 == NEXARC_PARTIAL)
    }

    /// The path an entry would be written to (relative, checked), or nil when the engine would block it.
    public static func safeRelativePath(_ path: String) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let size = buf.count
        let ok = buf.withUnsafeMutableBufferPointer { nexarc_safe_relative_path(path, $0.baseAddress, size) }
        guard ok != 0 else { return nil }
        let s = buf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return s.isEmpty ? nil : s
    }

    /// Which engine reads this file ("zip/tar family", "7-Zip", "RAR").
    public static func engineName(for url: URL) -> String {
        let e = nexarc_detect(url.path)
        if e == NEXARC_ENGINE_7Z { return "7-Zip" }
        if e == NEXARC_ENGINE_RAR { return "RAR" }
        return "libarchive"
    }

    // MARK: Helpers

    private static func makeOpen(password: String?, charset: String?, strings: CStrings) -> nexarc_open_options {
        var o = nexarc_open_options()
        o.engine = NEXARC_ENGINE_AUTO
        o.password = strings.get((password?.isEmpty ?? true) ? nil : password)
        o.charset = strings.get((charset?.isEmpty ?? true) ? nil : charset)
        return o
    }

    private static func withMessage(_ body: (UnsafeMutablePointer<CChar>, Int) -> nexarc_status) -> (nexarc_status, String) {
        let size = 1024
        let buf = UnsafeMutablePointer<CChar>.allocate(capacity: size)
        defer { buf.deallocate() }
        buf.initialize(repeating: 0, count: size)
        let status = body(buf, size)
        return (status, String(cString: buf))
    }

    private static func withVolumes<R>(_ urls: [URL], _ body: (UnsafePointer<UnsafePointer<CChar>?>, Int32) -> R) -> R {
        let dup: [UnsafeMutablePointer<CChar>?] = urls.map { strdup($0.path) }
        defer { for p in dup { free(p) } }
        let consts: [UnsafePointer<CChar>?] = dup.map { $0.map { UnsafePointer($0) } }
        return consts.withUnsafeBufferPointer { body($0.baseAddress!, Int32(urls.count)) }
    }

    static func check(_ status: nexarc_status, _ message: String, allowPartial: Bool) throws {
        if status == NEXARC_OK { return }
        if status == NEXARC_PARTIAL {
            if allowPartial { return }
            throw ArchiveError.failed(message)
        }
        if status == NEXARC_NEED_PASSWORD { throw ArchiveError.needsPassword }
        if status == NEXARC_BAD_PASSWORD { throw ArchiveError.wrongPassword }
        if status == NEXARC_CANCELLED { throw CancellationError() }
        if status == NEXARC_UNSUPPORTED { throw ArchiveError.unsupported(message) }
        if status == NEXARC_DAMAGED { throw ArchiveError.damaged(message) }
        if status == NEXARC_MISSING_VOLUME { throw ArchiveError.missingVolume(message) }
        if status == NEXARC_LIMIT { throw ArchiveError.limit(message) }
        if status == NEXARC_IO { throw ArchiveError.io(message) }
        throw ArchiveError.failed(message)
    }
}

/// strdup'd C strings that live as long as this object.
final class CStrings {
    private var pointers: [UnsafeMutablePointer<CChar>] = []
    func get(_ s: String?) -> UnsafePointer<CChar>? {
        guard let s, let p = strdup(s) else { return nil }
        pointers.append(p)
        return UnsafePointer(p)
    }
    deinit { for p in pointers { free(p) } }
}

/// Receives the C callbacks. The engine may call progress from a worker thread, so state is locked.
final class Bridge: @unchecked Sendable {
    private let lock = NSLock()
    private let cancel: CancelFlag?
    private let progress: ArchiveProgress?
    private var lastReport = DispatchTime(uptimeNanoseconds: 0)
    var collectEntries = false
    private(set) var entries: [ArchiveEntry] = []
    private(set) var reports: [EntryReport] = []

    init(cancel: CancelFlag?, progress: ArchiveProgress?) {
        self.cancel = cancel
        self.progress = progress
    }

    func withCallbacks<R>(_ body: (UnsafePointer<nexarc_callbacks>) -> R) -> R {
        var cb = nexarc_callbacks()
        cb.ctx = Unmanaged.passUnretained(self).toOpaque()
        cb.entry = { ctx, entry in
            guard let ctx, let entry else { return 1 }
            let me = Unmanaged<Bridge>.fromOpaque(ctx).takeUnretainedValue()
            return me.onEntry(entry.pointee) ? 0 : 1
        }
        cb.progress = { ctx, done, total, current in
            guard let ctx else { return 0 }
            let me = Unmanaged<Bridge>.fromOpaque(ctx).takeUnretainedValue()
            return me.onProgress(done, total, current) ? 1 : 0
        }
        cb.report = { ctx, index, path, result, outPath, message in
            guard let ctx else { return }
            let me = Unmanaged<Bridge>.fromOpaque(ctx).takeUnretainedValue()
            me.onReport(index: Int(index), path: path.map { String(cString: $0) } ?? "",
                        result: Int(result.rawValue), outPath: outPath.map { String(cString: $0) },
                        message: message.map { String(cString: $0) })
        }
        return withExtendedLifetime(self) { withUnsafePointer(to: &cb) { body($0) } }
    }

    private func onEntry(_ e: nexarc_entry) -> Bool {
        if cancel?.isCancelled == true { return false }
        guard collectEntries else { return true }
        let entry = ArchiveEntry(
            index: Int(e.index),
            path: e.path.map { String(cString: $0) } ?? "",
            size: e.size,
            packed: e.packed,
            modified: e.mtime > 0 ? Date(timeIntervalSince1970: TimeInterval(e.mtime)) : nil,
            crc: e.has_crc != 0 ? e.crc : nil,
            isFolder: e.is_dir != 0,
            isSymlink: e.is_symlink != 0,
            isHardlink: e.is_hardlink != 0,
            isEncrypted: e.is_encrypted != 0,
            linkTarget: e.link_target.map { String(cString: $0) }
        )
        lock.lock(); entries.append(entry); lock.unlock()
        return true
    }

    /// Returns true to cancel.
    private func onProgress(_ done: UInt64, _ total: UInt64, _ current: UnsafePointer<CChar>?) -> Bool {
        if cancel?.isCancelled == true { return true }
        guard let progress else { return false }
        let now = DispatchTime.now()
        lock.lock()
        let due = now.uptimeNanoseconds &- lastReport.uptimeNanoseconds > 100_000_000 || (total > 0 && done >= total)
        if due { lastReport = now }
        lock.unlock()
        if due { progress(done, total, current.map { String(cString: $0) } ?? "") }
        return false
    }

    private func onReport(index: Int, path: String, result: Int, outPath: String?, message: String?) {
        let outcome = EntryReport.Outcome(rawValue: result) ?? .failed
        let r = EntryReport(index: index, path: path, outcome: outcome, output: outPath.map { URL(fileURLWithPath: $0) },
                            message: (message?.isEmpty ?? true) ? nil : message)
        lock.lock(); reports.append(r); lock.unlock()
    }
}
