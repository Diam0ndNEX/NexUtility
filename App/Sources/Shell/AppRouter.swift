import SwiftUI
import NexCore
import NexUI

/// Top-level sections. Raw values are stored (tab customization, deep links): don't rename.
enum AppTab: String, CaseIterable, Identifiable {
    case home, tools, files, history, settings, search
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "Home"
        case .tools: "Tools"
        case .files: "Files"
        case .history: "History"
        case .settings: "Settings"
        case .search: "Search"
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"
        case .tools: "square.grid.2x2"
        case .files: "folder"
        case .history: "clock.arrow.circlepath"
        case .settings: "gearshape"
        case .search: "magnifyingglass"
        }
    }
}

/// Navigation state for one window: selected tab and the stack in each tab.
@MainActor
@Observable
final class AppRouter {
    var tab: AppTab = .home
    var homePath = NavigationPath()
    var historyPath = NavigationPath()
    var searchPath = NavigationPath()
    var settingsPath = NavigationPath()
    /// Tools tab (split view): selected category and tool.
    var toolsCategory: ToolCategory? = .documents
    var toolsSelection: String?
    var showingInbox = false

    init() {
        // Launch arguments used by the UI tour (UITests/): -NexStartTab tools -NexStartTool documents.hash ...
        let d = UserDefaults.standard
        if let c = d.string(forKey: "NexStartCategory").flatMap(ToolCategory.init(rawValue:)) { open(category: c) }
        if let id = d.string(forKey: "NexStartTool") { open(toolID: id) }
        if let t = d.string(forKey: "NexStartTab").flatMap(AppTab.init(rawValue:)) { tab = t }
        if let p = d.string(forKey: "NexStartSetting").flatMap(SettingsPage.init(rawValue:)) { open(setting: p) }
        if d.bool(forKey: "NexStartInbox") { showingInbox = true }
    }

    func open(toolID: String) {
        guard ToolRegistry.shared.tool(id: toolID) != nil else { return }
        if let tool = ToolRegistry.shared.tool(id: toolID) { toolsCategory = tool.info.category }
        toolsSelection = toolID
        tab = .tools
    }

    func open(category: ToolCategory) {
        toolsCategory = category
        toolsSelection = nil
        tab = .tools
    }

    func open(setting: SettingsPage) {
        tab = .settings
        settingsPath = NavigationPath()
        settingsPath.append(setting)
    }

    func showInbox() {
        tab = .home
        showingInbox = true
    }

    func handle(url: URL) {
        if let link = DeepLink(url: url) {
            switch link {
            case .tool(let id): open(toolID: id)
            case .category(let c): open(category: c)
            case .tab(let t): if let tab = AppTab(rawValue: t) { self.tab = tab }
            case .inbox: showInbox()
            }
            return
        }
        if url.isFileURL {
            // "Open in NexUtility" / "Copy to NexUtility" from another app.
            do {
                let inboxPath = NexPaths.inbox.standardizedFileURL.path
                if !url.standardizedFileURL.path.hasPrefix(inboxPath + "/") { try Inbox.add(url) }
                showInbox()
            } catch {
                NexLog.error("open", "could not take \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }
}
