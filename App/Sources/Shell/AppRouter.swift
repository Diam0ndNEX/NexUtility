import SwiftUI
import NexCore
import NexUI

/// Top-level sections. Raw values are stored (tab customization, deep links): don't rename.
enum AppTab: String, CaseIterable, Identifiable {
    case home, tools, files, settings, search
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "Home"
        case .tools: "Tools"
        case .files: "Files"
        case .settings: "Settings"
        case .search: "Search"
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"
        case .tools: "square.grid.2x2"
        case .files: "folder"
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
    var searchPath = NavigationPath()
    var settingsPath = NavigationPath()
    /// Tools tab (split view): selected category and tool.
    var toolsCategory: ToolCategory? = .documents
    var toolsSelection: String?
    var showingInbox = false
    var searchQuery = ""
    /// UI tour (launch argument -NexTour YES): the next screen to show.
    var tourStep = 0

    init() {
        // Launch arguments used by the UI tour (UITests/): -NexStartTab tools -NexStartTool documents.hash ...
        let d = UserDefaults.standard
        if let c = d.string(forKey: "NexStartCategory").flatMap(ToolCategory.init(rawValue:)) { open(category: c) }
        if let id = d.string(forKey: "NexStartTool") { open(toolID: id) }
        if let t = d.string(forKey: "NexStartTab") { handle(url: DeepLink.tab(t).url) }
        if let p = d.string(forKey: "NexStartSetting").flatMap(SettingsPage.init(rawValue:)) { open(setting: p) }
        if d.bool(forKey: "NexStartInbox") { showingInbox = true }
        if let q = d.string(forKey: "NexSearchQuery") { searchQuery = q }
    }

    /// The fixed screens, then every registered tool (screenshot named by tool id), so a new tool gets
    /// a screenshot without anyone editing the tour.
    static var tourSteps: [String] {
        ["tab/home", "tab/tools", "tool/documents.hash", "category/network", "tab/files", "tab/history",
         "search/sha", "tab/settings", "setting/appearance", "setting/capabilities", "setting/about", "inbox"]
            + ToolRegistry.shared.all.map { "tool/\($0.id)" }
    }

    /// Name of the screen the tour shows now ("" before the first step, "end" after the last).
    var tourStepName = ""

    /// Moves the UI tour to its next screen.
    func advanceTour() {
        let steps = Self.tourSteps
        guard tourStep < steps.count else { tourStepName = "end"; return }
        let step = steps[tourStep]
        tourStep += 1
        tourStepName = step.replacingOccurrences(of: "/", with: "-")
        showingInbox = false
        if step.hasPrefix("search/") {
            searchQuery = String(step.dropFirst(7))
            tab = .search
        } else if step.hasPrefix("setting/"), let page = SettingsPage(rawValue: String(step.dropFirst(8))) {
            open(setting: page)
        } else if let url = URL(string: "\(AppInfo.urlScheme)://\(step)") {
            homePath = NavigationPath()
            settingsPath = NavigationPath()
            toolsSelection = nil
            handle(url: url)
        }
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

    /// History lives under Home (iPhone shows at most five tabs).
    func showHistory() {
        tab = .home
        homePath = NavigationPath()
        homePath.append(HomeRoute.history)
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
            case .tab(let t):
                if t == "history" { showHistory() } else if let tab = AppTab(rawValue: t) { self.tab = tab }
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
