import Testing
import NexCore
import NexUI
@testable import NexNet

@MainActor
@Suite struct NexNetModuleTests {
    @Test func toolsAreWellFormed() {
        let registry = ToolRegistry()
        registry.register([NexNetModule.self])
        #expect(registry.problems.isEmpty, "\(registry.problems)")
        for tool in NexNetModule.tools {
            #expect(tool.info.category == .network)
            #expect(!tool.info.title.isEmpty && !tool.info.subtitle.isEmpty && !tool.info.symbol.isEmpty)
        }
    }
}
