import Foundation

/// The Inbox: one folder for everything that arrives from outside (share sheet, Open In, drag and drop,
/// web server, clipboard). Tools pick files up from here.
public enum Inbox {
    /// Copies (or moves) a file into the Inbox and returns its new URL.
    @discardableResult
    public static func add(_ url: URL, move: Bool = false) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: NexPaths.inbox, withIntermediateDirectories: true)
        let dest = NexPaths.uniqueURL(in: NexPaths.inbox, fileName: url.lastPathComponent)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if move { try fm.moveItem(at: url, to: dest) } else { try fm.copyItem(at: url, to: dest) }
        return dest
    }

    /// Saves text as a .txt file in the Inbox.
    @discardableResult
    public static func add(text: String, name: String = "Text") throws -> URL {
        try FileManager.default.createDirectory(at: NexPaths.inbox, withIntermediateDirectories: true)
        let dest = NexPaths.uniqueURL(in: NexPaths.inbox, fileName: "\(name).txt")
        try Data(text.utf8).write(to: dest, options: .atomic)
        return dest
    }

    /// Moves whatever the share extension left in the App Group inbox into the app's Inbox. Returns the count.
    @discardableResult
    public static func collectFromAppGroup() -> Int {
        guard let shared = AppGroup.inbox,
              let items = try? FileManager.default.contentsOfDirectory(at: shared, includingPropertiesForKeys: nil)
        else { return 0 }
        var n = 0
        for item in items where !item.lastPathComponent.hasPrefix(".") {
            if (try? add(item, move: true)) != nil { n += 1 }
        }
        if n > 0 { NexLog.info("inbox", "collected \(n) item(s) from the share extension") }
        return n
    }

    public static func items() -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: NexPaths.inbox, includingPropertiesForKeys: keys,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
    }

    /// Deletes Inbox items older than `days` (0 = keep forever).
    @discardableResult
    public static func clean(olderThanDays days: Int, now: Date = Date()) -> Int {
        guard days > 0 else { return 0 }
        var n = 0
        for url in items() {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            if now.timeIntervalSince(date) > Double(days) * 86400, (try? FileManager.default.removeItem(at: url)) != nil { n += 1 }
        }
        return n
    }
}

/// Runs `body` with security-scoped access to `url` (files picked from outside the app).
public enum SecurityScoped {
    public static func access<T>(_ url: URL, _ body: () throws -> T) rethrows -> T {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        return try body()
    }
}
