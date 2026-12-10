import Foundation
import NexCore

/// Where a document tool saves its results. Part of every tool's options, so presets keep it.
public struct OutputOptions: Codable, Sendable, Equatable {
    public enum Destination: String, Codable, Sendable, CaseIterable, Identifiable {
        case outputFolder, replaceOriginal
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .outputFolder: "Save a New File"
            case .replaceOriginal: "Replace the Original"
            }
        }
    }
    public var destination: Destination = .outputFolder
    /// {name} {n} {count} {start} {end} {date} {page}
    public var nameTemplate: String
    public init(nameTemplate: String, destination: Destination = .outputFolder) {
        self.nameTemplate = nameTemplate; self.destination = destination
    }
}

public enum DocsOutput {
    /// The output folder: the one picked in Settings (security-scoped bookmark) or "NexUtility Output".
    /// Shortcuts actions set this so results go to a temporary folder and come back to Shortcuts as files.
    @TaskLocal static var folderOverride: URL?

    public static var folder: URL {
        if let folderOverride { return folderOverride }
        if let data = UserDefaults.standard.data(forKey: SettingsKey.outputFolderBookmark) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale), !stale {
                return url
            }
        }
        return NexPaths.defaultOutputFolder
    }

    /// Moves a finished workspace file to its destination and returns where it ended up.
    /// `original` is the input file (needed for Replace the Original; must be a single input).
    @discardableResult
    public static func deliver(_ file: URL, name: String, original: URL?, options: OutputOptions,
                               context: JobContext) throws -> URL {
        if options.destination == .replaceOriginal, let original {
            try overwrite(original, with: file)
            try? FileManager.default.removeItem(at: file)
            return original
        }
        let target = folder
        let scoped = target.startAccessingSecurityScopedResource()
        defer { if scoped { target.stopAccessingSecurityScopedResource() } }
        return try context.commit(file, to: target, name: name)
    }

    /// Writes the new bytes into the original file. Only file access is granted for picked files (not
    /// their folder), so the file is rewritten in place rather than swapped.
    static func overwrite(_ original: URL, with file: URL) throws {
        try SecurityScoped.access(original) {
            var coordError: NSError?
            var thrown: Error?
            NSFileCoordinator().coordinate(writingItemAt: original, options: .forReplacing, error: &coordError) { url in
                do {
                    let input = try FileHandle(forReadingFrom: file)
                    defer { try? input.close() }
                    let out = try FileHandle(forWritingTo: url)
                    defer { try? out.close() }
                    try out.truncate(atOffset: 0)
                    while let chunk = try input.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
                        try out.write(contentsOf: chunk)
                    }
                    try out.synchronize()
                } catch { thrown = error }
            }
            if let e = coordError ?? thrown { throw e }
        }
    }

    /// File size in bytes (0 when unknown).
    public static func size(_ url: URL) -> Int64 {
        SecurityScoped.access(url) {
            Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
}

/// One file a tool produced, for the result list.
public struct DocsResultFile: Sendable, Identifiable, Hashable {
    public var id: URL { url }
    public let url: URL
    public let pages: Int?
    public let bytes: Int64
    public let note: String?
    public init(url: URL, pages: Int? = nil, bytes: Int64? = nil, note: String? = nil) {
        self.url = url; self.pages = pages; self.note = note
        self.bytes = bytes ?? DocsOutput.size(url)
    }
}

/// What a document job returns: files plus a line for History and the result area.
public struct DocsResult: Sendable {
    public var files: [DocsResultFile]
    public var summary: String
    public var details: [String]
    /// Recognized or extracted text the result area can show and copy.
    public var text: String?
    public init(files: [DocsResultFile], summary: String, details: [String] = [], text: String? = nil) {
        self.files = files; self.summary = summary; self.details = details; self.text = text
    }
    public var jobSummary: JobSummary { JobSummary(summary, outputs: files.map(\.url)) }
}

extension Int {
    /// "1 page", "3 pages".
    func counted(_ word: String) -> String { "\(self) \(word)\(self == 1 ? "" : "s")" }
}
