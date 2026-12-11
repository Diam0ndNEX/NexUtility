import Foundation
import Testing
import NexCore
@testable import NexArchive

/// Engine and operation tests. The C layer has its own, much larger suite (CTests, run on Linux);
/// these check the Swift wrapper and that the engines work on iOS.
@Suite struct ArchiveEngineTests {
    static let rar5 = "UmFyIRoHAQDz4YLrCwEFBwAGAQGAgIAAicZf2iYCAwvpAgSwCaSDAs1wynyABQEIdGVzdC5iaW4KAxOLV6xb+BitHsr0ZQEnZWBUH1V2Xb+UknHJz2WWWQxw2WWTGMWSE4ZCSSThkJCSSSQk45JJIQhJJCEJJJCSSEISEs21b3t9Mw6AfR0Drj+eup/3Qf732vfdea86X+gAQAEAyCCfn49vX08vHv7uzr6uno5+Xk4+Lh4N/d3NrZ19bV1NPS0M/NzMrJyMfGxcTDwb+9vLu5uLe2tbSzsrGvrq2rqqmnpaSjoqGgn52cm5mXlpSTSyUjIR6FAfjoyKiYc6cNmoaEgoB+fHt6eHZ0c3Jxb21raWdlY2FfXVtZV1VTITf1/I/QJT6JTn+ESXRYowZ5YXajgppimUF+ZC0XadRjLDOMCoR/+glMZpCl9lUKxWVguLAZFoNy4HdeEGwA8xBIyCeZhWNAumoZbYN5uHg4Bgcg+uYROgpnYYDwNt6Hu9h1fQjfxYQI0YMecKHk0Jg2L44OY6HCIEqeGFFjtjQ/nxUIBsIQ0IhNIxnJAvJQAdd1ZRAwUEAA=="
    static let rarEncrypted = "UmFyIRoHAM+QcwAADQAAAAAAAABd/HQkhC8AIAAAABAAAAADXIatpqVMMUMdMwcAtIEAAGZvby50eHRPA7zZ1hZM30VAGpKSiN8VK46ez3C5QOjJR+bO1r9E4rg1qJzoZTcBB0V0JIQvACAAAAAQAAAAA77ikM2mTDFDHTMHALSBAABiYXIudHh0TwO82dYWTN9wdHpIiYgPZlt95Qa5ch6oJVX4yjcBo+308RTzI2TRocQ9ewBABwA="   // password 12345678

    static func tempDir(_ name: String) throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("arch-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Folder "Set" with two text files, a subfolder and an empty folder.
    static func sampleFolder(in dir: URL) throws -> URL {
        let src = dir.appendingPathComponent("Set", isDirectory: true)
        try FileManager.default.createDirectory(at: src.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: src.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        try Data(String(repeating: "hello archive\n", count: 500).utf8).write(to: src.appendingPathComponent("a.txt"))
        try Data("Grüße 👋".utf8).write(to: src.appendingPathComponent("Sub/ü file.txt"))
        try Data([0]).write(to: src.appendingPathComponent(".DS_Store"))
        return src
    }

    @Test(arguments: [ArchiveFormat.zip, .sevenZip, .tarGz, .tarXz, .tarZst, .tarBz2, .tar, .iso])
    func roundTrip(format: ArchiveFormat) throws {
        let dir = try Self.tempDir("rt")
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = try Self.sampleFolder(in: dir)
        let (items, bytes) = try CreateOperation.collectItems([src], excludeJunk: true, includeHidden: false)
        #expect(!items.contains { $0.name.hasSuffix(".DS_Store") })
        #expect(bytes > 0)
        var s = EngineCreateSettings()
        s.format = format
        let out = dir.appendingPathComponent("out.\(format.fileExtension)")
        try ArchiveEngine.create(out, items: items, settings: s)
        let entries = try ArchiveEngine.list([out])
        let files = Set(entries.filter { !$0.isFolder }.map(\.cleanPath))
        #expect(files == ["Set/a.txt", "Set/Sub/ü file.txt"], "\(format): \(files)")
        let dest = try Self.tempDir("rt-x")
        defer { try? FileManager.default.removeItem(at: dest) }
        let (reports, partial) = try ArchiveEngine.extract([out], to: dest)
        #expect(!partial)
        #expect(reports.allSatisfy { $0.outcome == .ok })
        let text = try String(contentsOf: dest.appendingPathComponent("Set/Sub/ü file.txt"), encoding: .utf8)
        #expect(text == "Grüße 👋")
        if format != .iso {
            var isDir: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Set/Empty").path, isDirectory: &isDir) && isDir.boolValue)
        }
    }

    @Test(arguments: [ArchiveFormat.zip, .sevenZip])
    func passwords(format: ArchiveFormat) throws {
        let dir = try Self.tempDir("pw")
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = try Self.sampleFolder(in: dir)
        let (items, _) = try CreateOperation.collectItems([src], excludeJunk: true, includeHidden: false)
        var s = EngineCreateSettings()
        s.format = format
        s.password = "s3cret"
        s.encryptNames = true
        let out = dir.appendingPathComponent("enc.\(format.fileExtension)")
        try ArchiveEngine.create(out, items: items, settings: s)
        let dest = try Self.tempDir("pw-x")
        defer { try? FileManager.default.removeItem(at: dest) }
        #expect(throws: ArchiveError.needsPassword) { _ = try ArchiveEngine.extract([out], to: dest) }
        #expect(throws: ArchiveError.wrongPassword) { _ = try ArchiveEngine.extract([out], password: "nope", to: dest) }
        let (reports, _) = try ArchiveEngine.extract([out], password: "s3cret", to: dest)
        #expect(reports.filter { $0.outcome == .ok }.count >= 2)
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Set/a.txt").path))
    }

    @Test func rar() throws {
        let dir = try Self.tempDir("rar")
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appendingPathComponent("r5.rar")
        try Data(base64Encoded: Self.rar5)!.write(to: plain)
        let entries = try ArchiveEngine.list([plain])
        #expect(!entries.isEmpty)
        let (reports, _) = try ArchiveEngine.extract([plain], to: nil)
        #expect(!reports.isEmpty && reports.allSatisfy { $0.outcome == .ok })

        let enc = dir.appendingPathComponent("enc.rar")
        try Data(base64Encoded: Self.rarEncrypted)!.write(to: enc)
        let dest = try Self.tempDir("rar-x")
        defer { try? FileManager.default.removeItem(at: dest) }
        #expect(throws: ArchiveError.needsPassword) { _ = try ArchiveEngine.extract([enc], to: dest) }
        #expect(throws: ArchiveError.wrongPassword) { _ = try ArchiveEngine.extract([enc], password: "wrong", to: dest) }
        let (ok, _) = try ArchiveEngine.extract([enc], password: "12345678", to: dest)
        #expect(ok.contains { $0.outcome == .ok })
    }

    @Test func unsafePaths() {
        #expect(ArchiveEngine.safeRelativePath("../evil") == nil)
        #expect(ArchiveEngine.safeRelativePath("a/../../b") == nil)
        #expect(ArchiveEngine.safeRelativePath("/etc/passwd") == "etc/passwd")
        #expect(ArchiveEngine.safeRelativePath("C:\\Windows\\x.ini") == "Windows/x.ini")
        #expect(ArchiveEngine.safeRelativePath("ok/file.txt") == "ok/file.txt")
    }

    @Test func notAnArchive() throws {
        let dir = try Self.tempDir("plain")
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("notes.txt")
        try Data("just text".utf8).write(to: f)
        #expect(throws: ArchiveError.self) { _ = try ArchiveEngine.list([f]) }
    }

    @Test func splitAndJoin() throws {
        let dir = try Self.tempDir("split")
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("big.bin")
        let data = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try data.write(to: f)
        let parts = try ArchiveEngine.split(f, into: dir, partSize: 30_000)
        #expect(parts.map(\.lastPathComponent) == ["big.bin.001", "big.bin.002", "big.bin.003", "big.bin.004"])
        let joined = dir.appendingPathComponent("joined.bin")
        try ArchiveEngine.join(SplitJoinOperation.order(parts.reversed()), into: joined)
        #expect(try Data(contentsOf: joined) == data)
        #expect(SplitJoinOperation.joinedName(parts[0]) == "big.bin")
    }
}

@Suite struct ArchiveNamingTests {
    @Test func volumeSets() {
        let names = ["Movie.part1.rar", "Movie.part2.rar", "Movie.part10.rar", "Other.rar", "Old.rar", "Old.r00", "Old.r01",
                     "Big.7z.002", "Big.7z.001", "Z.zip", "Z.z01", "Z.z02", "notes.txt"]
        #expect(ArchiveFiles.volumes(for: "Movie.part2.rar", among: names) == ["Movie.part1.rar", "Movie.part2.rar", "Movie.part10.rar"])
        #expect(ArchiveFiles.volumes(for: "Old.r01", among: names) == ["Old.rar", "Old.r00", "Old.r01"])
        #expect(ArchiveFiles.volumes(for: "Big.7z.002", among: names) == ["Big.7z.001", "Big.7z.002"])
        #expect(ArchiveFiles.volumes(for: "Z.zip", among: names) == ["Z.z01", "Z.z02", "Z.zip"])
        #expect(ArchiveFiles.volumes(for: "Other.rar", among: names) == ["Other.rar"])
        #expect(ArchiveFiles.volumes(for: "notes.txt", among: names) == ["notes.txt"])
    }

    @Test func groupingPickedFiles() {
        let dir = URL(fileURLWithPath: "/tmp/nonexistent-\(UUID().uuidString)")
        let urls = ["A.part1.rar", "A.part2.rar", "b.zip"].map { dir.appendingPathComponent($0) }
        let groups = ArchiveFiles.group(urls)
        #expect(groups.count == 2)
        #expect(groups[0].map(\.lastPathComponent) == ["A.part1.rar", "A.part2.rar"])
        #expect(ArchiveFiles.missingParts(["x.7z.001", "x.7z.003"].map { dir.appendingPathComponent($0) }) == [2])
    }

    @Test func baseNames() {
        func b(_ s: String) -> String { ArchiveFiles.baseName(URL(fileURLWithPath: "/x/" + s)) }
        #expect(b("Photos.tar.gz") == "Photos")
        #expect(b("Set.part1.rar") == "Set")
        #expect(b("Big.7z.001") == "Big")
        #expect(b("doc.zip") == "doc")
        #expect(b("report.pdf.gz") == "report.pdf")
        #expect(ArchiveFiles.isArchive(URL(fileURLWithPath: "/x/a.r00")))
        #expect(!ArchiveFiles.isArchive(URL(fileURLWithPath: "/x/a.pdf")))
    }

    @Test func outputNames() {
        var o = CreateOperation.Options()
        o.format = .tarXz
        #expect(CreateOperation.outputName(for: [URL(fileURLWithPath: "/x/a.txt"), URL(fileURLWithPath: "/x/b.txt")], options: o) == "Archive.tar.xz")
        o.name = "Backup.tar.xz"
        #expect(CreateOperation.outputName(for: [], options: o) == "Backup.tar.xz")
        #expect(CreateOperation.isJunk("._photo.jpg") && CreateOperation.isJunk("__MACOSX") && !CreateOperation.isJunk("photo.jpg"))
    }

    @Test func tree() {
        let entries = [
            ArchiveEntry(index: 0, path: "Top/a.txt", size: 10),
            ArchiveEntry(index: 1, path: "Top/Sub/b.txt", size: 5),
            ArchiveEntry(index: 2, path: "root.txt", size: 1),
            ArchiveEntry(index: 3, path: "Top/Empty/", size: 0, isFolder: true),
        ]
        let t = ArchiveTree.build(entries)
        #expect(t[""]?.map(\.name) == ["Top", "root.txt"])
        #expect(t["Top"]?.map(\.name) == ["Empty", "Sub", "a.txt"])
        #expect(t[""]?.first?.size == 15)
        let top = t[""]!.first!
        #expect(ArchiveTree.indices(of: [top], in: entries) == [0, 1, 3])
    }

    @Test func batchRenamePlan() async throws {
        let dir = try ArchiveEngineTests.tempDir("ren")
        defer { try? FileManager.default.removeItem(at: dir) }
        let urls = try ["IMG_1.JPG", "IMG_2.JPG", "keep.txt"].map { n -> URL in
            let u = dir.appendingPathComponent(n)
            try Data(n.utf8).write(to: u)
            return u
        }
        var r = RenameRules()
        r.find = "IMG_"
        r.replace = "Trip "
        r.newExtension = "jpg"
        let plans = BatchRename.plan(Array(urls.prefix(2)), rules: r)
        #expect(plans.map(\.newName) == ["Trip 1.jpg", "Trip 2.jpg"])
        var n = RenameRules()
        n.numbers = .replace
        n.baseName = "keep"
        n.digits = 1
        n.separator = ""
        let clash = BatchRename.plan([urls[0]], rules: n)
        #expect(clash[0].newName == "keep1.JPG" && clash[0].problem == nil)
        var o = BatchRenameOperation.Options()
        o.rules = r.stack
        let ws = try ArchiveEngineTests.tempDir("ren-ws")
        let record = try await BatchRenameOperation(folder: dir, items: plans.map { RenameItem.read($0.url) })
            .run(options: o, context: JobContext(workspace: ws) { _ in })
        #expect(Set(record.renamed.values.map(\.lastPathComponent)) == ["Trip 1.jpg", "Trip 2.jpg"])
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Trip 2.jpg").path))
        #expect(try BatchRenameOperation.undo(record, folder: dir) == 2)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("IMG_2.JPG").path))
        var typed = RenameRules()
        typed.fileTypes = "txt"
        #expect(BatchRename.eligible(urls, rules: typed).map(\.lastPathComponent) == ["keep.txt"])
    }
}

@Suite struct ArchiveOperationTests {
    @Test func extractCreateAndNested() async throws {
        let dir = try ArchiveEngineTests.tempDir("op")
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = try ArchiveEngineTests.sampleFolder(in: dir)
        // inner.zip inside the folder, then the folder into outer.7z
        let ws1 = try ArchiveEngineTests.tempDir("ws1")
        var co = CreateOperation.Options()
        co.format = .zip
        co.name = "inner"
        let inner = try await CreateOperation(sources: [src.appendingPathComponent("Sub")], folder: src)
            .run(options: co, context: JobContext(workspace: ws1) { _ in })
        #expect(inner.files.first?.lastPathComponent == "inner.zip")
        co.format = .sevenZip
        co.name = "outer"
        let ws2 = try ArchiveEngineTests.tempDir("ws2")
        let outer = try await CreateOperation(sources: [src], password: "pw", folder: dir)
            .run(options: co, context: JobContext(workspace: ws2) { _ in })
        let archive = try #require(outer.files.first)

        let target = try ArchiveEngineTests.tempDir("target")
        var xo = ExtractOperation.Options()
        xo.extractNested = true
        let ws3 = try ArchiveEngineTests.tempDir("ws3")
        await #expect(throws: ArchiveError.needsPassword) {
            _ = try await ExtractOperation(archives: [[archive]], folder: target).run(options: xo, context: JobContext(workspace: ws3) { _ in })
        }
        let r = try await ExtractOperation(archives: [[archive]], password: "pw", folder: target)
            .run(options: xo, context: JobContext(workspace: ws3) { _ in })
        #expect(r.problems.isEmpty)
        // Smart folder rule: one top-level folder "Set" goes straight into target; inner.zip became a folder.
        #expect(r.outputs.map(\.lastPathComponent) == ["Set"])
        let nested = target.appendingPathComponent("Set/inner/Sub/ü file.txt")
        #expect(FileManager.default.fileExists(atPath: nested.path))
        #expect(!FileManager.default.fileExists(atPath: target.appendingPathComponent("Set/inner.zip").path))
    }

    @Test func presets() {
        var o = CreateOperation.Options()
        CreatePreset.smallest.apply(to: &o)
        #expect(o.format == .sevenZip && o.level == 9)
        CreatePreset.linuxTarball.apply(to: &o)
        #expect(o.format == .tarGz)
        #expect(CreatePreset.encrypted7z.needsPassword)
    }
}

/// The rename engine's own checks (adopted from the Documents group with the engine).
@Suite struct ArchiveRenameEngineTests {
    private func item(_ name: String, taken: Date? = nil) -> RenameItem {
        RenameItem(url: URL(fileURLWithPath: "/tmp/x/\(name)"), modified: Date(timeIntervalSince1970: 0), taken: taken)
    }

    @Test func rulesApplyInOrder() {
        let items = [item("IMG_0001.JPG"), item("IMG_0002.JPG")]
        let names = BatchRename.newNames(items, rules: [
            .replace(find: "img_", with: "Trip ", caseSensitive: false),
            .number(start: 1, step: 1, padding: 3, atStart: false, separator: "-"),
            .changeExtension("jpg"),
        ])
        #expect(names == ["Trip 0001-001.jpg", "Trip 0002-002.jpg"])
        #expect(BatchRename.newNames([item("Café Über.txt")], rules: [.transliterate]) == ["Cafe Uber.txt"])
        #expect(BatchRename.newNames([item("a  b .txt")], rules: [.trim, .changeCase(.upper)]) == ["A B.txt"])
        #expect(BatchRename.newNames([item("report-2024.pdf")], rules: [.regex(pattern: "(\\d{4})", template: "[$1]")]) == ["report-[2024].pdf"])
        let taken = ISO8601DateFormatter().date(from: "2026-12-10T10:00:00Z")!
        let photo = BatchRename.newNames([item("IMG_1.HEIC", taken: taken)], rules: RenameRules.presets[0].1.stack)
        #expect(photo.first?.hasSuffix("_001.HEIC") == true)
        #expect(photo.first?.hasPrefix("2026-12-") == true)
    }

    @Test func conflictsAreFound() {
        let items = [item("a.txt"), item("b.txt")]
        let names = BatchRename.newNames(items, rules: [.regex(pattern: ".*", template: "same")])
        #expect(BatchRename.conflicts(items, newNames: names, existing: []) == [0, 1])
        #expect(BatchRename.conflicts([item("a.txt")], newNames: ["c.txt"], existing: ["c.txt"]) == [0])
        #expect(BatchRename.conflicts([item("a.txt"), item("b.txt")], newNames: ["b.txt", "a.txt"], existing: ["a.txt", "b.txt"]).isEmpty)
    }

    @Test func renameSwapsAndUndoes() async throws {
        let folder = try ArchiveEngineTests.tempDir("swap")
        defer { try? FileManager.default.removeItem(at: folder) }
        for n in ["a.txt", "b.txt", "c.txt"] { try Data(n.utf8).write(to: folder.appendingPathComponent(n)) }
        let items = ["a.txt", "b.txt"].map { RenameItem(url: folder.appendingPathComponent($0)) }
        var o = BatchRenameOperation.Options()
        o.rules = [.regex(pattern: "^a$", template: "TMP"), .regex(pattern: "^b$", template: "a"), .regex(pattern: "^TMP$", template: "b")]
        let ws = try ArchiveEngineTests.tempDir("swap-ws")
        let record = try await BatchRenameOperation(folder: folder, items: items).run(options: o, context: JobContext(workspace: ws) { _ in })
        #expect(record.renamed.count == 2)
        #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "b.txt")
        #expect(try String(contentsOf: folder.appendingPathComponent("b.txt"), encoding: .utf8) == "a.txt")
        #expect(try BatchRenameOperation.undo(record, folder: folder) == 2)
        #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "a.txt")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted()
        #expect(left == ["a.txt", "b.txt", "c.txt"])
    }
}
