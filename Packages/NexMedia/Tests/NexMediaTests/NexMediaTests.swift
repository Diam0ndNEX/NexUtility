import Testing
import NexCore
import NexUI
@testable import NexMedia

@MainActor
@Suite struct NexMediaModuleTests {
    @Test func toolsAreWellFormed() {
        let registry = ToolRegistry()
        registry.register([NexMediaModule.self])
        #expect(registry.problems.isEmpty, "\(registry.problems)")
        for tool in NexMediaModule.tools {
            #expect(tool.info.category == .media)
            #expect(!tool.info.title.isEmpty && !tool.info.subtitle.isEmpty && !tool.info.symbol.isEmpty)
        }
    }
}
