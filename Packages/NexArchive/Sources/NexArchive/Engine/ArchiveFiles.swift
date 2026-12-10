import Foundation
import NexCore

/// Recognising archives and multi-part sets by name.
public enum ArchiveFiles {
    /// Extensions NexUtility opens as archives.
    public static let extensions: Set<String> = [
        "zip", "zipx", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "zst", "tzst", "lz4",
        "tlz4", "lzma", "tlz", "lz", "z", "iso", "cab", "cpio", "ar", "deb", "lha", "lzh", "warc", "jar", "apk",
        "ipa", "xpi", "cbz", "cbr", "cb7",
    ]

    /// Two-part extensions shown as one ("tar.gz").
    static let compoundTails: Set<String> = ["gz", "bz2", "xz", "zst", "lz4", "lzma", "z", "lz"]

    /// True when the name looks like an archive or a part of a multi-part set.
    public static func isArchive(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if extensions.contains(ext) { return true }
        if isPartNumber(ext) { return true }                         // .001, .z01, .r00
        return false
    }

    /// ".001", ".r00", ".z01" style extensions.
    static func isPartNumber(_ ext: String) -> Bool {
        if ext.count == 3, ext.allSatisfy(\.isNumber) { return true }
        if ext.count == 3, let f = ext.first, f == "r" || f == "z", ext.dropFirst().allSatisfy(\.isNumber) { return true }
        return false
    }

    /// File name without the archive extension(s): "Photos.tar.gz" → "Photos", "Set.part1.rar" → "Set",
    /// "Big.7z.001" → "Big".
    public static func baseName(_ url: URL) -> String {
        var name = url.lastPathComponent
        func dropExt() {
            let ns = name as NSString
            if !ns.pathExtension.isEmpty { name = ns.deletingPathExtension }
        }
        var ext = (name as NSString).pathExtension.lowercased()
        if isPartNumber(ext) { dropExt(); ext = (name as NSString).pathExtension.lowercased() }
        if let r = name.range(of: #"\.part\d+\.rar$"#, options: [.regularExpression, .caseInsensitive]) {
            name.removeSubrange(r)
            return name.isEmpty ? "Archive" : name
        }
        if extensions.contains(ext) || isPartNumber(ext) {
            dropExt()
            if compoundTails.contains(ext), (name as NSString).pathExtension.lowercased() == "tar" { dropExt() }
        }
        return name.isEmpty ? "Archive" : name
    }

    /// All parts of the multi-part set `url` belongs to, in reading order. Just `[url]` for a normal archive
    /// or when the folder can't be listed (a single file picked from Files: pick all parts together instead).
    public static func volumes(for url: URL) -> [URL] {
        let folder = url.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [url] }
        return volumes(for: url.lastPathComponent, among: names).map { folder.appendingPathComponent($0) }
    }

    /// Same as `volumes(for:)` on names only (testable).
    public static func volumes(for name: String, among names: [String]) -> [String] {
        let lower = name.lowercased()
        let ns = name as NSString
        let ext = ns.pathExtension.lowercased()

        // Name.part1.rar, Name.part02.rar ...
        if let m = lower.range(of: #"\.part\d+\.rar$"#, options: .regularExpression) {
            let stem = String(lower[..<m.lowerBound])
            let parts = names.compactMap { n -> (Int, String)? in
                let l = n.lowercased()
                guard l.hasPrefix(stem + ".part"), l.hasSuffix(".rar") else { return nil }
                let mid = l.dropFirst(stem.count + 5).dropLast(4)
                guard !mid.isEmpty, mid.allSatisfy(\.isNumber), let i = Int(mid) else { return nil }
                return (i, n)
            }
            return parts.count > 1 ? parts.sorted { $0.0 < $1.0 }.map(\.1) : [name]
        }

        // Name.rar + Name.r00, Name.r01 ...  (old RAR volumes)
        if ext == "rar" || (ext.count == 3 && ext.first == "r" && isPartNumber(ext)) {
            let stem = ns.deletingPathExtension.lowercased()
            var first: String?
            var rest: [(Int, String)] = []
            for n in names {
                let nn = n as NSString
                guard nn.deletingPathExtension.lowercased() == stem else { continue }
                let e = nn.pathExtension.lowercased()
                if e == "rar" { first = n } else if e.count == 3, e.first == "r", let i = Int(e.dropFirst()) { rest.append((i, n)) }
            }
            if let first, !rest.isEmpty { return [first] + rest.sorted { $0.0 < $1.0 }.map(\.1) }
            return [name]
        }

        // Name.zip + Name.z01, Name.z02 ... (split zip: .z01 first, .zip last)
        if ext == "zip" || (ext.count == 3 && ext.first == "z" && isPartNumber(ext)) {
            let stem = ns.deletingPathExtension.lowercased()
            var last: String?
            var parts: [(Int, String)] = []
            for n in names {
                let nn = n as NSString
                guard nn.deletingPathExtension.lowercased() == stem else { continue }
                let e = nn.pathExtension.lowercased()
                if e == "zip" { last = n } else if e.count == 3, e.first == "z", let i = Int(e.dropFirst()) { parts.append((i, n)) }
            }
            if let last, !parts.isEmpty { return parts.sorted { $0.0 < $1.0 }.map(\.1) + [last] }
            return [name]
        }

        // Name.7z.001, Name.zip.001, Name.001 ...
        if ext.count == 3, ext.allSatisfy(\.isNumber) {
            let stem = ns.deletingPathExtension.lowercased()
            let parts = names.compactMap { n -> (Int, String)? in
                let nn = n as NSString
                let e = nn.pathExtension
                guard nn.deletingPathExtension.lowercased() == stem, e.count == 3, let i = Int(e) else { return nil }
                return (i, n)
            }
            return parts.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return [name]
    }

    /// Groups picked files into archives: parts of one set become one entry (in order); other files stay single.
    public static func group(_ urls: [URL]) -> [[URL]] {
        var used = Set<URL>()
        var out: [[URL]] = []
        let byFolder = Dictionary(grouping: urls) { $0.deletingLastPathComponent() }
        for url in urls where !used.contains(url) {
            let siblings = byFolder[url.deletingLastPathComponent()] ?? [url]
            let names = siblings.map(\.lastPathComponent)
            let fromPicked = volumes(for: url.lastPathComponent, among: names)
            let folder = url.deletingLastPathComponent()
            var set = fromPicked.map { folder.appendingPathComponent($0) }
            if set.count <= 1 {
                // Only one part picked: look for the others next to it (works inside NexUtility's own folders).
                let onDisk = volumes(for: url)
                if onDisk.count > 1 { set = onDisk }
            }
            if set.isEmpty { set = [url] }
            for u in set { used.insert(u) }
            used.insert(url)
            out.append(set)
        }
        return out
    }

    /// Gaps in a numbered set ("part 3 is missing"). Empty when complete or not numbered.
    public static func missingParts(_ volumes: [URL]) -> [Int] {
        let numbers: [Int] = volumes.compactMap { url in
            let n = url.lastPathComponent.lowercased()
            if let r = n.range(of: #"\.part(\d+)\.rar$"#, options: .regularExpression) {
                return Int(n[r].dropFirst(5).dropLast(4))
            }
            let e = url.pathExtension.lowercased()
            if e.count == 3, e.allSatisfy(\.isNumber) { return Int(e) }
            return nil
        }
        guard numbers.count == volumes.count, let lo = numbers.min(), let hi = numbers.max() else { return [] }
        let have = Set(numbers)
        return (lo...hi).filter { !have.contains($0) }
    }
}

/// Free space on the volume that holds `url`.
public enum DiskSpace {
    public static func available(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let v = values?.volumeAvailableCapacityForImportantUsage, v > 0 { return v }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    public static func total(at url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity.map(Int64.init)
    }

    /// Throws when `needed` bytes (plus 200 MB headroom) don't fit at `url`.
    public static func ensure(_ needed: UInt64, at url: URL) throws {
        guard needed > 0, let free = available(at: url) else { return }
        let headroom: Int64 = 200 * 1024 * 1024
        if Int64(clamping: needed) + headroom > free {
            throw JobFailure("Not enough free space: needs \(ByteFormat.string(Int64(clamping: needed))), "
                             + "\(ByteFormat.string(max(free, 0))) available.")
        }
    }
}

/// iCloud Drive and Files: make sure a picked file is local before the engine reads it.
public enum FileAccess {
    /// Downloads an iCloud placeholder (blocking) through file coordination. Returns the readable URL.
    @discardableResult
    public static func prepareForReading(_ url: URL) throws -> URL {
        let isUbiquitous = (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem ?? false
        guard isUbiquitous else { return url }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var coordError: NSError?
        var readable = url
        var thrown: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordError) { u in
            readable = u
            if !FileManager.default.isReadableFile(atPath: u.path) { thrown = JobFailure("\(url.lastPathComponent) couldn't be downloaded from iCloud.") }
        }
        if let coordError { throw coordError }
        if let thrown { throw thrown }
        return readable
    }

    /// Runs `body` with security-scoped access to every URL.
    public static func accessing<T>(_ urls: [URL], _ body: () throws -> T) rethrows -> T {
        let started = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
        defer { for (u, ok) in started where ok { u.stopAccessingSecurityScopedResource() } }
        return try body()
    }
}
