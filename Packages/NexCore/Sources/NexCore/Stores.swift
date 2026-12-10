import Foundation
import Observation

/// A favorite tool. `order` sorts the Home grid (drag to reorder).
public struct FavoriteRecord: SyncRecord, Hashable {
    public var id: String          // tool id
    public var order: Double
    public var modifiedAt: Date
    public var isDeleted: Bool
    public init(toolID: String, order: Double, modifiedAt: Date = Date()) {
        self.id = toolID; self.order = order; self.modifiedAt = modifiedAt; self.isDeleted = false
    }
}

/// A recently opened tool.
public struct RecentRecord: SyncRecord, Hashable {
    public var id: String          // tool id
    public var modifiedAt: Date    // last opened
    public var isDeleted: Bool
    public init(toolID: String, openedAt: Date = Date()) {
        self.id = toolID; self.modifiedAt = openedAt; self.isDeleted = false
    }
}

/// One finished, failed or cancelled job. Metadata only: output files stay where they were saved.
public struct HistoryRecord: SyncRecord, Hashable {
    public enum Status: String, Codable, Sendable { case succeeded, failed, cancelled }
    public var id: String
    public var toolID: String
    public var title: String
    public var summary: String
    public var status: Status
    public var startedAt: Date
    public var duration: TimeInterval
    /// JSON of the options the job ran with (re-run and presets use it).
    public var optionsJSON: String?
    /// Output file paths (relative to Documents when inside it, else absolute).
    public var outputs: [String]
    public var modifiedAt: Date
    public var isDeleted: Bool

    public init(id: String = UUID().uuidString, toolID: String, title: String, summary: String, status: Status,
                startedAt: Date, duration: TimeInterval, optionsJSON: String? = nil, outputs: [String] = []) {
        self.id = id; self.toolID = toolID; self.title = title; self.summary = summary; self.status = status
        self.startedAt = startedAt; self.duration = duration; self.optionsJSON = optionsJSON; self.outputs = outputs
        self.modifiedAt = startedAt.addingTimeInterval(duration); self.isDeleted = false
    }
}

/// Saved options for a tool.
public struct PresetRecord: SyncRecord, Hashable {
    public var id: String
    public var toolID: String
    public var name: String
    public var optionsJSON: String
    public var modifiedAt: Date
    public var isDeleted: Bool
    public init(id: String = UUID().uuidString, toolID: String, name: String, optionsJSON: String, modifiedAt: Date = Date()) {
        self.id = id; self.toolID = toolID; self.name = name; self.optionsJSON = optionsJSON
        self.modifiedAt = modifiedAt; self.isDeleted = false
    }
}

/// The stores every tool shares. One instance lives for the whole app (`LibraryStores.shared`).
@MainActor
@Observable
public final class LibraryStores {
    public static let shared = LibraryStores()

    public let favorites: RecordStore<FavoriteRecord>
    public let recents: RecordStore<RecentRecord>
    public let history: RecordStore<HistoryRecord>
    public let presets: RecordStore<PresetRecord>

    public init(directory: URL = NexPaths.recordsDirectory) {
        favorites = RecordStore(name: "favorites", directory: directory)
        recents = RecordStore(name: "recents", directory: directory, limit: 30)
        history = RecordStore(name: "history", directory: directory, limit: 2000)
        presets = RecordStore(name: "presets", directory: directory)
    }

    // MARK: Favorites

    public var favoriteIDs: [String] { favorites.records.sorted { $0.order < $1.order }.map(\.id) }
    public func isFavorite(_ toolID: String) -> Bool { favorites.record(id: toolID) != nil }

    public func toggleFavorite(_ toolID: String) {
        if isFavorite(toolID) {
            favorites.delete(id: toolID)
        } else {
            let next = (favorites.records.map(\.order).max() ?? 0) + 1
            favorites.upsert(FavoriteRecord(toolID: toolID, order: next))
        }
    }

    /// Saves a new order for the favorites (Home grid drag and drop).
    public func reorderFavorites(_ ids: [String]) {
        for (i, id) in ids.enumerated() {
            if var r = favorites.record(id: id), r.order != Double(i) {
                r.order = Double(i)
                favorites.upsert(r)
            }
        }
    }

    // MARK: Recents

    public var recentIDs: [String] { recents.records.sorted { $0.modifiedAt > $1.modifiedAt }.map(\.id) }
    public func noteOpened(_ toolID: String) { recents.upsert(RecentRecord(toolID: toolID)) }

    // MARK: History

    public var historyNewestFirst: [HistoryRecord] { history.records.sorted { $0.startedAt > $1.startedAt } }
    public func history(for toolID: String) -> [HistoryRecord] { historyNewestFirst.filter { $0.toolID == toolID } }

    // MARK: Presets

    public func presets(for toolID: String) -> [PresetRecord] {
        presets.records.filter { $0.toolID == toolID }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func savePreset<O: Encodable>(_ options: O, name: String, toolID: String) throws {
        let json = String(decoding: try NexJSON.encoder.encode(options), as: UTF8.self)
        presets.upsert(PresetRecord(toolID: toolID, name: name, optionsJSON: json))
    }

    public static func decodeOptions<O: Decodable>(_ type: O.Type, from json: String) -> O? {
        try? NexJSON.decoder.decode(O.self, from: Data(json.utf8))
    }
}
