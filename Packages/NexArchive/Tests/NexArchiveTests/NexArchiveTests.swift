import Foundation
import Testing
import NexCore
import NexUI
@testable import NexArchive

@MainActor
@Suite struct NexArchiveModuleTests {
    @Test func toolsAreWellFormed() {
        let registry = ToolRegistry()
        registry.register([NexArchiveModule.self])
        #expect(registry.problems.isEmpty, "\(registry.problems)")
        for tool in NexArchiveModule.tools {
            #expect(tool.info.category == .archives)
            #expect(!tool.info.title.isEmpty && !tool.info.subtitle.isEmpty && !tool.info.symbol.isEmpty)
        }
    }
}


@Suite struct FileOpsTests {
    @Test func namesAndRename() throws {
        #expect(FileOps.isValidName("Report.pdf"))
        #expect(!FileOps.isValidName(""))
        #expect(!FileOps.isValidName("a/b"))
        #expect(!FileOps.isValidName(".hidden"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: a)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Folder"), withIntermediateDirectories: true)
        try FileOps.rename(a, to: "b.txt")
        let listed = FileOps.list(dir, sort: .name)
        #expect(listed.map(\.name) == ["Folder", "b.txt"])
        #expect(listed.first?.isFolder == true)
        #expect(throws: JobFailure.self) { try FileOps.rename(dir.appendingPathComponent("b.txt"), to: "Folder") }
    }
}
