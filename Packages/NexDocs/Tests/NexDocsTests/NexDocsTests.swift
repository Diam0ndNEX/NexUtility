import Foundation
import Testing
import NexCore
import NexUI
@testable import NexDocs

@MainActor
@Suite struct NexDocsModuleTests {
    @Test func toolsAreWellFormed() {
        let registry = ToolRegistry()
        registry.register([NexDocsModule.self])
        #expect(registry.problems.isEmpty, "\(registry.problems)")
        for tool in NexDocsModule.tools {
            #expect(tool.info.category == .documents)
            #expect(!tool.info.title.isEmpty && !tool.info.subtitle.isEmpty && !tool.info.symbol.isEmpty)
        }
    }
}

@Suite struct HashTests {
    private func run(_ input: HashOperation.Input, _ algs: Set<HashAlgorithm>) async throws -> [HashResult] {
        let ctx = JobContext(workspace: FileManager.default.temporaryDirectory) { _ in }
        return try await HashOperation(input: input).run(options: .init(algorithms: algs), context: ctx)
    }

    @Test func knownVectors() async throws {
        let r = try await run(.text("abc"), Set(HashAlgorithm.allCases))
        let d = try #require(r.first?.digests)
        #expect(d[.md5] == "900150983cd24fb0d6963f7d28e17f72")
        #expect(d[.sha1] == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(d[.sha256] == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(d[.crc32] == "352441c2")
    }

    @Test func emptyText() async throws {
        let d = try #require(try await run(.text(""), [.sha256, .crc32]).first?.digests)
        #expect(d[.sha256] == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(d[.crc32] == "00000000")
    }

    @Test func fileMatchesTextAcrossChunks() async throws {
        let text = String(repeating: "NexUtility ", count: 900_000) // ~9.9 MB, more than two chunks
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hash-\(UUID().uuidString).txt")
        try Data(text.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let fromFile = try await run(.files([url]), [.sha256, .md5, .crc32])
        let fromText = try await run(.text(text), [.sha256, .md5, .crc32])
        #expect(fromFile.first?.digests == fromText.first?.digests)
        #expect(fromFile.first?.size == Int64(text.utf8.count))
    }

    @Test func compare() {
        let r = [HashResult(name: "a", size: 0, digests: [.sha256: "abcd", .md5: "ef01"])]
        #expect(HashOperation.match(" 0xEF01 ", in: r)?.1 == .md5)
        #expect(HashOperation.match("1234", in: r) == nil)
    }

    @Test func noAlgorithmFails() async {
        await #expect(throws: JobFailure.self) { _ = try await run(.text("x"), []) }
    }
}
