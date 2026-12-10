import SwiftUI
import Testing
import NexCore
@testable import NexUI

private enum GoodModule: ToolModule {
    static let category = ToolCategory.developer
    @MainActor static var tools: [ToolDescriptor] {
        [ToolDescriptor(id: "developer.a", title: "A", subtitle: "", symbol: "a.circle", category: .developer) { Text("A") },
         ToolDescriptor(id: "developer.b", title: "B", subtitle: "", symbol: "b.circle", category: .developer) { Text("B") }]
    }
}

private enum BadModule: ToolModule {
    static let category = ToolCategory.network
    @MainActor static var tools: [ToolDescriptor] {
        [ToolDescriptor(id: "developer.a", title: "Dup", subtitle: "", symbol: "x", category: .developer) { Text("") },
         ToolDescriptor(id: "network.Bad", title: "Bad", subtitle: "", symbol: "x", category: .network) { Text("") }]
    }
}

@MainActor
@Suite struct RegistryTests {
    @Test func registersAndFinds() {
        let r = ToolRegistry()
        r.register([GoodModule.self])
        #expect(r.problems.isEmpty)
        #expect(r.tools(in: .developer).map(\.id) == ["developer.a", "developer.b"])
        #expect(r.tool(id: "developer.b")?.info.title == "B")
        #expect(r.searchItems.count == 2)
    }

    @Test func reportsProblems() {
        let r = ToolRegistry()
        r.register([GoodModule.self, BadModule.self])
        #expect(r.problems.count == 3) // wrong category, duplicate, bad id
        #expect(r.all.count == 3)
    }

    @Test func hexColors() {
        #expect(Color(hex: "#FF0000") == Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 1))
    }
}
