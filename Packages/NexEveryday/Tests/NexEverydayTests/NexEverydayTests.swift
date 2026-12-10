import Testing
import NexCore
import NexUI
@testable import NexEveryday

@MainActor
@Suite struct NexEverydayModuleTests {
    @Test func toolsAreWellFormed() {
        let registry = ToolRegistry()
        registry.register([NexEverydayModule.self])
        #expect(registry.problems.isEmpty, "\(registry.problems)")
        for tool in NexEverydayModule.tools {
            #expect(tool.info.category == .everyday)
            #expect(!tool.info.title.isEmpty && !tool.info.subtitle.isEmpty && !tool.info.symbol.isEmpty)
        }
    }
}
