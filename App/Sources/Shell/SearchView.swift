import SwiftUI
import NexCore
import NexUI

/// Global search across every tool and settings page.
struct SearchView: View {
    @Environment(AppRouter.self) private var router
    @Environment(LibraryStores.self) private var library
    @State private var query = UserDefaults.standard.string(forKey: "NexSearchQuery") ?? ""

    private var items: [SearchItem] { ToolRegistry.shared.searchItems + SettingsPage.searchItems }

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.searchPath) {
            List {
                if query.isEmpty {
                    let recents = library.recentIDs.prefix(6).compactMap { ToolRegistry.shared.tool(id: $0)?.info }
                    if !recents.isEmpty {
                        Section("Recent") {
                            ForEach(recents) { info in NavigationLink(value: ToolRoute(id: info.id)) { ToolRow(info) } }
                        }
                    }
                    Section("Categories") {
                        ForEach(ToolCategory.allCases) { c in
                            Button { router.open(category: c) } label: {
                                Label { Text(c.title) } icon: { ToolIcon(symbol: c.symbol, tint: c.tint, size: 28) }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                } else {
                    let results = SearchRanker.rank(items, query: query)
                    ForEach(results) { item in
                        switch item.kind {
                        case .tool:
                            if let info = ToolRegistry.shared.tool(id: item.id)?.info {
                                NavigationLink(value: ToolRoute(id: info.id)) { ToolRow(info) }
                            }
                        case .setting:
                            Button {
                                if let page = SettingsPage(searchID: item.id) { router.open(setting: page) }
                            } label: {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(item.title)
                                        Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                } icon: { ToolIcon(symbol: item.symbol, tint: .gray, size: 34) }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .overlay {
                if !query.isEmpty && SearchRanker.rank(items, query: query).isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle("Search")
            .searchable(text: $query, placement: .automatic, prompt: "Tools, formats, settings")
            .navigationDestination(for: ToolRoute.self) { ToolHostView(toolID: $0.id) }
        }
    }
}
