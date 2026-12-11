import Foundation
import Observation
import NexCore

public struct ClipItem: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, link, image }
    public var id = UUID()
    public var date = Date()
    public var kind: Kind
    public var text: String
    /// File name inside the store folder for images.
    public var imageFile: String?
    public var pinned = false

    public init(kind: Kind, text: String, imageFile: String? = nil, date: Date = Date()) {
        self.kind = kind; self.text = text; self.imageFile = imageFile; self.date = date
    }
}

/// Clipboard history kept on this device (Application Support/NexUtility/Clipboard).
@MainActor
@Observable
public final class ClipboardStore {
    public static let shared = ClipboardStore(folder: NexPaths.appSupport.appendingPathComponent("Clipboard", isDirectory: true))
    public static let limit = 500

    public private(set) var items: [ClipItem] = []
    @ObservationIgnored public let folder: URL
    @ObservationIgnored private var fileURL: URL { folder.appendingPathComponent("history.json") }

    public init(folder: URL) {
        self.folder = folder
        if let data = try? Data(contentsOf: folder.appendingPathComponent("history.json")),
           let list = try? NexJSON.decoder.decode([ClipItem].self, from: data) {
            items = list
        }
    }

    /// Adds text (newest first). The same text as the newest item just moves it to the top.
    @discardableResult
    public func add(text: String, date: Date = Date()) -> ClipItem? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let kind: ClipItem.Kind = (URL(string: trimmed).map { $0.scheme != nil && $0.host != nil } ?? false) && !trimmed.contains(" ") ? .link : .text
        if let i = items.firstIndex(where: { $0.kind != .image && $0.text == text }) {
            var existing = items.remove(at: i)
            existing.date = date
            items.insert(existing, at: 0)
            save()
            return existing
        }
        let item = ClipItem(kind: kind, text: text, date: date)
        items.insert(item, at: 0)
        trim()
        save()
        return item
    }

    @discardableResult
    public func add(imagePNG data: Data, date: Date = Date()) -> ClipItem? {
        guard !data.isEmpty else { return nil }
        let name = "\(UUID().uuidString).png"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch {
            NexLog.error("clipboard", "image save failed: \(error.localizedDescription)")
            return nil
        }
        let item = ClipItem(kind: .image, text: "Image", imageFile: name, date: date)
        items.insert(item, at: 0)
        trim()
        save()
        return item
    }

    public func imageURL(_ item: ClipItem) -> URL? { item.imageFile.map { folder.appendingPathComponent($0) } }

    public func togglePin(_ item: ClipItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[i].pinned.toggle()
        save()
    }

    public func delete(_ item: ClipItem) {
        items.removeAll { $0.id == item.id }
        if let url = imageURL(item) { try? FileManager.default.removeItem(at: url) }
        save()
    }

    /// Removes everything except pinned items.
    public func clearUnpinned() {
        for item in items where !item.pinned { if let url = imageURL(item) { try? FileManager.default.removeItem(at: url) } }
        items.removeAll { !$0.pinned }
        save()
    }

    public func search(_ query: String) -> [ClipItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let base = q.isEmpty ? items : items.filter { $0.text.localizedCaseInsensitiveContains(q) }
        return base.filter(\.pinned) + base.filter { !$0.pinned }
    }

    /// Keeps at most `limit` unpinned items.
    private func trim() {
        var unpinned = 0
        var keep: [ClipItem] = []
        for item in items {
            if item.pinned { keep.append(item); continue }
            unpinned += 1
            if unpinned <= Self.limit { keep.append(item) } else if let url = imageURL(item) { try? FileManager.default.removeItem(at: url) }
        }
        items = keep
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try NexJSON.encoder.encode(items).write(to: fileURL, options: .atomic)
        } catch {
            NexLog.error("clipboard", "save failed: \(error.localizedDescription)")
        }
    }
}
