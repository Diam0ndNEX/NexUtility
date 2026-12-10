import Testing
import NexCore
import NexUI
@testable import NexDevice

@MainActor
@Suite struct NexDeviceModuleTests {
    @Test func toolsAreWellFormed() {
        let registry = ToolRegistry()
        registry.register([NexDeviceModule.self])
        #expect(registry.problems.isEmpty, "\(registry.problems)")
        for tool in NexDeviceModule.tools {
            #expect(tool.info.category == .device)
            #expect(!tool.info.title.isEmpty && !tool.info.subtitle.isEmpty && !tool.info.symbol.isEmpty)
        }
    }
}
