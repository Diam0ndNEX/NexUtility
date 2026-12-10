import Foundation
import NexCore
#if canImport(UIKit)
import UIKit
#endif

/// Folders the user added to the Files tab (iCloud Drive, On My iPhone, USB drives, other apps' folders).
/// Kept as bookmarks so access survives relaunches; no iCloud entitlement needed.
public struct FolderLocation: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var bookmark: Data
}

public enum Locations {
    static let key = "archives.locations"

    public static func all() -> [FolderLocation] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([FolderLocation].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [FolderLocation]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Adds a folder picked with the folder picker. Returns false when it can't be bookmarked.
    @discardableResult
    public static func add(_ url: URL) -> Bool {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return false }
        var list = all()
        if list.contains(where: { resolve($0)?.standardizedFileURL == url.standardizedFileURL }) { return true }
        list.append(FolderLocation(id: UUID(), name: url.lastPathComponent, bookmark: data))
        save(list)
        return true
    }

    public static func remove(_ id: UUID) {
        save(all().filter { $0.id != id })
    }

    nonisolated(unsafe) private static var opened: [UUID: URL] = [:]
    private static let lock = NSLock()

    /// Resolves a location and keeps its security scope open for the rest of the app's life.
    public static func resolve(_ location: FolderLocation) -> URL? {
        lock.lock(); defer { lock.unlock() }
        if let u = opened[location.id] { return u }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: location.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        _ = url.startAccessingSecurityScopedResource()
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            var list = all()
            if let i = list.firstIndex(where: { $0.id == location.id }) { list[i].bookmark = fresh; save(list) }
        }
        opened[location.id] = url
        return url
    }
}

/// Optional: extracts archives that arrive in the Inbox (share sheet, Open In, AirDrop) into NexUtility Output.
@MainActor
public enum InboxAutoExtract {
    public static let key = "archives.autoExtractInbox"
    static let doneKey = "archives.autoExtractDone"
    private static var started = false
    private static var running = false

    /// Called once at launch (from the module). Checks the Inbox now and whenever the app becomes active.
    public static func start() {
        guard !started else { return }
        started = true
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await run() }
        }
        #endif
    }

    public static func run() async {
        guard UserDefaults.standard.bool(forKey: key), !running, !DemoMode.isActive else { return }
        running = true
        defer { running = false }
        var done = Set(UserDefaults.standard.stringArray(forKey: doneKey) ?? [])
        let archives = ArchiveFiles.group(Inbox.items().filter { ArchiveFiles.isArchive($0) })
        for set in archives {
            guard let first = set.first else { continue }
            let mtime = (try? first.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
            let stamp = "\(first.lastPathComponent)|\(Int(mtime))"
            if done.contains(stamp) { continue }
            done.insert(stamp)
            UserDefaults.standard.set(Array(done.suffix(500)), forKey: doneKey)
            var options = OptionsStore.load("extract", ExtractOperation.Options())
            options.destination = .outputFolder
            options.deleteArchive = false
            _ = try? await JobRunner.shared.run(ExtractOperation(archives: [set]), options: options,
                                                title: "Auto-extract \(first.lastPathComponent)") { r in
                JobSummary("Extracted \(r.fileCount) files from the Inbox", outputs: r.outputs)
            }
        }
    }
}
