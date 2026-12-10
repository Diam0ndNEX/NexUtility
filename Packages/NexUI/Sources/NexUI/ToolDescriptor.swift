import SwiftUI
import NexCore

/// A tool as the app sees it: metadata plus the view that opens when you tap it.
public struct ToolDescriptor: Identifiable {
    public let info: ToolInfo
    private let builder: @MainActor () -> AnyView

    public var id: String { info.id }

    public init<V: View>(_ info: ToolInfo, @ViewBuilder view: @escaping @MainActor () -> V) {
        self.info = info
        self.builder = { AnyView(view()) }
    }

    public init<V: View>(id: String, title: String, subtitle: String, symbol: String, category: ToolCategory,
                         keywords: [String] = [], @ViewBuilder view: @escaping @MainActor () -> V) {
        self.init(ToolInfo(id: id, title: title, subtitle: subtitle, symbol: symbol, category: category, keywords: keywords), view: view)
    }

    @MainActor public func makeView() -> AnyView { builder() }
}

/// Every feature package exposes exactly one ToolModule (e.g. `NexDocsModule`). The app lists the modules once
/// (App/Sources/ToolModules.swift); adding a tool only touches the package's own module file.
public protocol ToolModule {
    static var category: ToolCategory { get }
    @MainActor static var tools: [ToolDescriptor] { get }
}

/// All registered tools. Filled once at launch from the module list.
@MainActor
public final class ToolRegistry {
    public static let shared = ToolRegistry()

    public private(set) var all: [ToolDescriptor] = []
    private var byID: [String: ToolDescriptor] = [:]
    /// Problems found while registering (duplicate or badly formed ids). Shown in Diagnostics and failed in tests.
    public private(set) var problems: [String] = []

    public init() {}

    public func register(_ modules: [any ToolModule.Type]) {
        all = []; byID = [:]; problems = []
        for module in modules {
            for tool in module.tools {
                if tool.info.category != module.category {
                    problems.append("\(tool.id): category \(tool.info.category.rawValue) but module is \(module.category.rawValue)")
                }
                if !tool.info.hasValidID { problems.append("\(tool.id): id must be \"<category>.<lowercase-name>\"") }
                if byID[tool.id] != nil { problems.append("\(tool.id): registered twice"); continue }
                byID[tool.id] = tool
                all.append(tool)
            }
        }
        for p in problems { NexLog.error("registry", p) }
    }

    public func tool(id: String) -> ToolDescriptor? { byID[id] }

    public func tools(in category: ToolCategory) -> [ToolDescriptor] {
        all.filter { $0.info.category == category }
            .sorted { $0.info.title.localizedStandardCompare($1.info.title) == .orderedAscending }
    }

    public var searchItems: [SearchItem] { all.map { SearchItem(tool: $0.info) } }
}
