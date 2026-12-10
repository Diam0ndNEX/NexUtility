import Foundation

/// Where NexUtility keeps things. Documents is visible in the Files app (UIFileSharingEnabled).
public enum NexPaths {
    public static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Default folder for tool results ("NexUtility Output" in Files).
    public static var defaultOutputFolder: URL { documents.appendingPathComponent("NexUtility Output", isDirectory: true) }

    /// Files sent from the share sheet, Open In, drag and drop or the web server wait here.
    public static var inbox: URL { documents.appendingPathComponent("Inbox", isDirectory: true) }

    /// Application Support/NexUtility: records, caches the user never sees.
    public static var appSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NexUtility", isDirectory: true)
    }

    public static var recordsDirectory: URL { appSupport.appendingPathComponent("Records", isDirectory: true) }

    /// Job workspaces. Each job gets its own folder, removed when the job ends.
    public static var jobsTemp: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("NexUtilityJobs", isDirectory: true)
    }

    /// Creates the standard folders (called at launch).
    public static func prepare() {
        for url in [defaultOutputFolder, inbox, recordsDirectory, jobsTemp] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    /// Path shown in history: relative to Documents when inside it.
    public static func displayPath(_ url: URL) -> String {
        let doc = documents.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        if p.hasPrefix(doc + "/") { return String(p.dropFirst(doc.count + 1)) }
        return p
    }

    /// Inverse of `displayPath`.
    public static func resolve(displayPath: String) -> URL {
        displayPath.hasPrefix("/") ? URL(fileURLWithPath: displayPath) : documents.appendingPathComponent(displayPath)
    }

    /// A file name that doesn't exist yet in `folder`: "name.ext", "name 2.ext", "name 3.ext"...
    public static func uniqueURL(in folder: URL, fileName: String) -> URL {
        let fm = FileManager.default
        var candidate = folder.appendingPathComponent(fileName)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let ext = (fileName as NSString).pathExtension
        let base = (fileName as NSString).deletingPathExtension
        var n = 2
        repeat {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = folder.appendingPathComponent(name)
            n += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }
}

/// The App Group shared by the app and its extensions. Sideload signing may drop or rename it, so the
/// identifier is discovered at launch (entitlement first, Info.plist `NexAppGroup` second) and every user
/// must cope with `container == nil`.
public enum AppGroup {
    nonisolated(unsafe) public static var identifier: String?

    public static var container: URL? {
        #if os(iOS) || os(macOS)
        guard let id = identifier else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
        #else
        return nil
        #endif
    }

    /// Shared inbox the share extension writes into.
    public static var inbox: URL? { container?.appendingPathComponent("Inbox", isDirectory: true) }

    /// Small JSON the widget reads (favorites, last update).
    public static var widgetSnapshotURL: URL? { container?.appendingPathComponent("widget.json") }

    /// Writes and reads back a test file. True when the container really works.
    public static func probeWritable() -> Bool {
        guard let dir = container else { return false }
        let url = dir.appendingPathComponent(".probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try Data("ok".utf8).write(to: url)
            return (try? Data(contentsOf: url)) == Data("ok".utf8)
        } catch { return false }
    }
}

/// What the app shares with the widget through the App Group.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var symbol: String
        public init(id: String, title: String, symbol: String) { self.id = id; self.title = title; self.symbol = symbol }
    }
    public var favorites: [Item]
    public var updatedAt: Date
    public init(favorites: [Item], updatedAt: Date = Date()) { self.favorites = favorites; self.updatedAt = updatedAt }

    public func write() {
        guard let url = AppGroup.widgetSnapshotURL, let data = try? NexJSON.encoder.encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    public static func read() -> WidgetSnapshot? {
        guard let url = AppGroup.widgetSnapshotURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? NexJSON.decoder.decode(WidgetSnapshot.self, from: data)
    }
}
