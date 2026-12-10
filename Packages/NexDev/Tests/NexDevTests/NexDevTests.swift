import Testing
import NexCore
import NexUI
@testable import NexDev

@MainActor
@Suite struct NexDevModuleTests {
    @Test func toolsAreWellFormed() {
        let registry = ToolRegistry()
        registry.register([NexDevModule.self])
        #expect(registry.problems.isEmpty, "\(registry.problems)")
        for tool in NexDevModule.tools {
            #expect(tool.info.category == .developer)
            #expect(!tool.info.title.isEmpty && !tool.info.subtitle.isEmpty && !tool.info.symbol.isEmpty)
        }
    }
}
