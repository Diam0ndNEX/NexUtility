import Foundation
import Observation

/// A record that can be stored, synced between devices and merged. Deletes are kept as tombstones
/// (`isDeleted`) so a delete on one device removes the record on the other one too.
public protocol SyncRecord: Codable, Identifiable, Sendable where ID == String {
    var id: String { get }
    var modifiedAt: Date { get set }
    var isDeleted: Bool { get set }
}

public enum RecordMerge {
    /// How long tombstones are kept before they are dropped.
    public static let tombstoneLifetime: TimeInterval = 30 * 24 * 3600

    /// Last edit wins per record id; tombstones older than `tombstoneLifetime` are dropped.
    public static func merge<R: SyncRecord>(_ local: [R], _ remote: [R], now: Date = Date()) -> [R] {
        var byID: [String: R] = [:]
        for r in local + remote {
            if let existing = byID[r.id], existing.modifiedAt >= r.modifiedAt { continue }
            byID[r.id] = r
        }
        return byID.values.filter { !$0.isDeleted || now.timeIntervalSince($0.modifiedAt) < tombstoneLifetime }
    }
}

/// One collection of records kept as a JSON file (Application Support/NexUtility/Records/<name>.json).
/// Main-actor and observable, so SwiftUI views update when it changes. Writes are atomic.
@MainActor
@Observable
public final class RecordStore<R: SyncRecord> {
    public let name: String
    public let fileURL: URL
    /// Every record including tombstones (what gets saved and synced).
    public private(set) var allRecords: [R] = []
    /// Records that are not deleted.
    public var records: [R] { allRecords.filter { !$0.isDeleted } }
    /// Optional cap; the oldest records (by modifiedAt) beyond it are removed for good.
    public let limit: Int?
    /// Called after every change (sync hooks in here).
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?

    public init(name: String, directory: URL = NexPaths.recordsDirectory, limit: Int? = nil) {
        self.name = name
        self.limit = limit
        self.fileURL = directory.appendingPathComponent("\(name).json")
        load()
    }

    public func record(id: String) -> R? { allRecords.first { $0.id == id && !$0.isDeleted } }

    /// Inserts or replaces a record and stamps `modifiedAt`.
    public func upsert(_ record: R, now: Date = Date()) {
        var r = record
        r.modifiedAt = now
        r.isDeleted = false
        if let i = allRecords.firstIndex(where: { $0.id == r.id }) { allRecords[i] = r } else { allRecords.append(r) }
        trim()
        save()
    }

    /// Marks a record deleted (tombstone).
    public func delete(id: String, now: Date = Date()) {
        guard let i = allRecords.firstIndex(where: { $0.id == id }) else { return }
        allRecords[i].isDeleted = true
        allRecords[i].modifiedAt = now
        save()
    }

    public func deleteAll(now: Date = Date()) {
        for i in allRecords.indices where !allRecords[i].isDeleted {
            allRecords[i].isDeleted = true
            allRecords[i].modifiedAt = now
        }
        save()
    }

    /// Merges records from another device (sync).
    public func merge(remote: [R], now: Date = Date()) {
        allRecords = RecordMerge.merge(allRecords, remote, now: now)
        trim()
        save()
    }

    public func reload() { load() }

    private func trim() {
        guard let limit else { return }
        let live = allRecords.filter { !$0.isDeleted }
        guard live.count > limit else { return }
        let drop = Set(live.sorted { $0.modifiedAt > $1.modifiedAt }.dropFirst(limit).map(\.id))
        allRecords.removeAll { drop.contains($0.id) }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { allRecords = []; return }
        allRecords = (try? NexJSON.decoder.decode([R].self, from: data)) ?? []
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try NexJSON.encoder.encode(allRecords)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NexLog.error("records", "saving \(name) failed: \(error.localizedDescription)")
        }
        onChange?()
    }
}

public enum NexJSON {
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
