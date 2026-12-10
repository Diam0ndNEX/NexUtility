import Foundation
import Testing
@testable import NexCore

private struct Note: SyncRecord, Equatable {
    var id: String
    var text: String
    var modifiedAt: Date
    var isDeleted: Bool = false
}

@Suite struct RecordMergeTests {
    @Test func lastEditWins() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let local = [Note(id: "a", text: "old", modifiedAt: t0)]
        let remote = [Note(id: "a", text: "new", modifiedAt: t0.addingTimeInterval(5))]
        let merged = RecordMerge.merge(local, remote, now: t0.addingTimeInterval(10))
        #expect(merged.count == 1)
        #expect(merged.first?.text == "new")
        #expect(RecordMerge.merge(remote, local, now: t0.addingTimeInterval(10)).first?.text == "new")
    }

    @Test func tombstoneDeletesOnOtherDeviceAndExpires() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let local = [Note(id: "a", text: "x", modifiedAt: t0)]
        let remote = [Note(id: "a", text: "x", modifiedAt: t0.addingTimeInterval(1), isDeleted: true)]
        let merged = RecordMerge.merge(local, remote, now: t0.addingTimeInterval(2))
        #expect(merged.first?.isDeleted == true)
        let later = RecordMerge.merge(merged, [], now: t0.addingTimeInterval(RecordMerge.tombstoneLifetime + 10))
        #expect(later.isEmpty)
    }

    @Test func keepsRecordsFromBothSides() {
        let t = Date()
        let merged = RecordMerge.merge([Note(id: "a", text: "1", modifiedAt: t)], [Note(id: "b", text: "2", modifiedAt: t)], now: t)
        #expect(Set(merged.map(\.id)) == ["a", "b"])
    }
}

@MainActor
@Suite struct RecordStoreTests {
    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nexcore-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func persistsAndReloads() {
        let dir = tempDir()
        let store = RecordStore<FavoriteRecord>(name: "fav", directory: dir)
        store.upsert(FavoriteRecord(toolID: "documents.hash", order: 1))
        let again = RecordStore<FavoriteRecord>(name: "fav", directory: dir)
        #expect(again.records.map(\.id) == ["documents.hash"])
        again.delete(id: "documents.hash")
        #expect(again.records.isEmpty)
        #expect(again.allRecords.count == 1) // tombstone kept for sync
    }

    @Test func limitDropsOldest() {
        let store = RecordStore<RecentRecord>(name: "rec", directory: tempDir(), limit: 2)
        let t = Date()
        store.upsert(RecentRecord(toolID: "a"), now: t)
        store.upsert(RecentRecord(toolID: "b"), now: t.addingTimeInterval(1))
        store.upsert(RecentRecord(toolID: "c"), now: t.addingTimeInterval(2))
        #expect(Set(store.records.map(\.id)) == ["b", "c"])
    }

    @Test func favoritesToggleAndOrder() {
        let lib = LibraryStores(directory: tempDir())
        lib.toggleFavorite("a"); lib.toggleFavorite("b"); lib.toggleFavorite("c")
        #expect(lib.favoriteIDs == ["a", "b", "c"])
        lib.reorderFavorites(["c", "a", "b"])
        #expect(lib.favoriteIDs == ["c", "a", "b"])
        lib.toggleFavorite("a")
        #expect(lib.favoriteIDs == ["c", "b"])
        #expect(!lib.isFavorite("a"))
    }

    @Test func presetsRoundTrip() throws {
        struct Opts: Codable, Equatable { var level: Int; var name: String }
        let lib = LibraryStores(directory: tempDir())
        try lib.savePreset(Opts(level: 3, name: "x"), name: "Small", toolID: "media.image")
        let p = try #require(lib.presets(for: "media.image").first)
        #expect(p.name == "Small")
        #expect(LibraryStores.decodeOptions(Opts.self, from: p.optionsJSON) == Opts(level: 3, name: "x"))
    }
}

@Suite struct SearchTests {
    let items = [
        SearchItem(tool: ToolInfo(id: "documents.hash", title: "Hash and Checksum", subtitle: "MD5, SHA-256 and more",
                                  symbol: "number", category: .documents, keywords: ["md5", "sha256", "crc32"])),
        SearchItem(tool: ToolInfo(id: "network.ping", title: "Ping", subtitle: "Reachability and latency",
                                  symbol: "dot.radiowaves.left.and.right", category: .network)),
        SearchItem(tool: ToolInfo(id: "documents.pdf-merge", title: "PDF Workbench", subtitle: "Merge, split, reorder",
                                  symbol: "doc", category: .documents)),
    ]

    @Test func titlePrefixBeatsSubtitle() {
        let r = SearchRanker.rank(items, query: "pdf")
        #expect(r.first?.id == "documents.pdf-merge")
    }

    @Test func keywordMatch() {
        #expect(SearchRanker.rank(items, query: "sha256").first?.id == "documents.hash")
    }

    @Test func allWordsMustMatch() {
        #expect(SearchRanker.rank(items, query: "ping md5").isEmpty)
    }

    @Test func typoTolerance() {
        #expect(SearchRanker.rank(items, query: "checksun").first?.id == "documents.hash")
    }

    @Test func diacriticsAndCase() {
        #expect(SearchRanker.normalize("Ünïcode  Tóol!") == "unicode tool")
    }

    @Test func toolIDShape() {
        #expect(ToolInfo(id: "documents.hash", title: "", subtitle: "", symbol: "", category: .documents).hasValidID)
        #expect(!ToolInfo(id: "docs.hash", title: "", subtitle: "", symbol: "", category: .documents).hasValidID)
        #expect(!ToolInfo(id: "documents.Hash", title: "", subtitle: "", symbol: "", category: .documents).hasValidID)
    }
}

@Suite struct DeepLinkTests {
    @Test func roundTrip() {
        for link in [DeepLink.tool("documents.hash"), .category(.network), .tab("home"), .inbox] {
            #expect(DeepLink(url: link.url) == link)
        }
        #expect(DeepLink(url: URL(string: "https://example.com")!) == nil)
        #expect(DeepLink(url: URL(string: "nexutility://category/nope")!) == nil)
    }
}

@Suite struct JobTests {
    struct Sleepy: ToolOperation {
        var toolID: String { "developer.test" }
        struct Options: Codable, Sendable { var steps: Int }
        func run(options: Options, context: JobContext) async throws -> Int {
            for i in 0..<options.steps {
                try context.checkCancellation()
                context.report(Double(i + 1) / Double(options.steps))
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            let file = context.workspace.appendingPathComponent("out.txt")
            try Data("done".utf8).write(to: file)
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("jobtest-\(UUID().uuidString)")
            try context.commit(file, to: dest)
            return options.steps
        }
    }

    @MainActor @Test func runsAndRecordsHistory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nexcore-jobs-\(UUID().uuidString)")
        let lib = LibraryStores(directory: dir)
        let runner = JobRunner(history: lib)
        let n = try await runner.run(Sleepy(), options: .init(steps: 5), title: "Test") { JobSummary("\($0) steps") }
        #expect(n == 5)
        #expect(lib.historyNewestFirst.first?.summary == "5 steps")
        #expect(lib.historyNewestFirst.first?.status == .succeeded)
        #expect(runner.jobs.first?.state == .succeeded("5 steps"))
    }

    @MainActor @Test func cancellationIsRecorded() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nexcore-jobs-\(UUID().uuidString)")
        let lib = LibraryStores(directory: dir)
        let runner = JobRunner(history: lib)
        let task = Task { @MainActor in
            try await runner.run(Sleepy(), options: .init(steps: 100_000), title: "Long") { _ in JobSummary("x") }
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(lib.historyNewestFirst.first?.status == .cancelled)
    }

    @Test func uniqueNames() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("uniq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data().write(to: dir.appendingPathComponent("a.txt"))
        #expect(NexPaths.uniqueURL(in: dir, fileName: "a.txt").lastPathComponent == "a 2.txt")
        #expect(NexPaths.uniqueURL(in: dir, fileName: "b.txt").lastPathComponent == "b.txt")
    }
}

@Suite struct ProfileTests {
    @Test func parsesEmbeddedPlist() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>Name</key><string>Test Profile</string>
        <key>TeamName</key><string>Team</string>
        <key>TeamIdentifier</key><array><string>ABCDE12345</string></array>
        <key>Entitlements</key><dict>
          <key>get-task-allow</key><true/>
          <key>com.apple.security.application-groups</key><array><string>group.x</string></array>
        </dict>
        <key>ProvisionedDevices</key><array><string>a</string><string>b</string></array>
        </dict></plist>
        """
        var data = Data([0x30, 0x80, 0x06, 0x09]) // fake CMS header bytes
        data.append(Data(plist.utf8))
        data.append(Data([0x00, 0x01]))
        let p = try #require(ProvisioningProfile.parse(data))
        #expect(p.name == "Test Profile")
        #expect(p.teamID == "ABCDE12345")
        #expect(p.isDevelopment)
        #expect(p.deviceCount == 2)
        #expect(p.entitlementKeys == ["com.apple.security.application-groups", "get-task-allow"])
        #expect(p.entitlementsDescription["com.apple.security.application-groups"] == "[group.x]")
    }
}
