import SwiftUI
import NexCore
import NexUI

/// Categories › tools › tool. Three columns on iPad, a stack on iPhone (NavigationSplitView collapses).
struct ToolsView: View {
    @Environment(AppRouter.self) private var router
    @State private var filter = ""
    @State private var visibility = NavigationSplitViewVisibility.all

    var body: some View {
        @Bindable var router = router
        NavigationSplitView(columnVisibility: $visibility) {
            List(selection: $router.toolsCategory) {
                ForEach(ToolCategory.allCases) { category in
                    NavigationLink(value: category) {
                        HStack(spacing: 12) {
                            ToolIcon(symbol: category.symbol, tint: category.tint, size: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(category.title)
                                Text(category.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text("\(ToolRegistry.shared.tools(in: category).count)")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Tools")
        } content: {
            if let category = router.toolsCategory {
                CategoryToolList(category: category, filter: filter, selection: $router.toolsSelection)
                    .searchable(text: $filter, prompt: "Filter \(category.shortTitle)")
            } else {
                ContentUnavailableView("Choose a category", systemImage: "square.grid.2x2")
            }
        } detail: {
            NavigationStack {
                if let id = router.toolsSelection {
                    ToolHostView(toolID: id)
                } else {
                    ContentUnavailableView("Choose a tool", systemImage: "wrench.and.screwdriver",
                                           description: Text("Pick a tool from the list, or drop files on a tool."))
                }
            }
        }
        .onChange(of: router.toolsCategory) { filter = "" }
    }
}

struct CategoryToolList: View {
    let category: ToolCategory
    let filter: String
    @Binding var selection: String?

    var body: some View {
        let all = ToolRegistry.shared.tools(in: category)
        let shown: [ToolDescriptor] = filter.isEmpty ? all : {
            let ids = SearchRanker.rank(all.map { SearchItem(tool: $0.info) }, query: filter).map(\.id)
            return ids.compactMap { ToolRegistry.shared.tool(id: $0) }
        }()
        List(selection: $selection) {
            ForEach(shown) { tool in
                NavigationLink(value: tool.id) { ToolRow(tool.info) }
            }
        }
        .overlay {
            if all.isEmpty {
                ContentUnavailableView("No tools in \(category.shortTitle) yet", systemImage: category.symbol,
                                       description: Text("Tools for this group arrive in an upcoming build."))
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: filter)
            }
        }
        .navigationTitle(category.title)
    }
}
