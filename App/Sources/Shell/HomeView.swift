import SwiftUI
import NexCore
import NexUI

struct HomeView: View {
    @Environment(AppRouter.self) private var router
    @Environment(LibraryStores.self) private var library
    @AppStorage(SettingsKey.showRecentsOnHome) private var showRecents = true
    @State private var importing = false
    @State private var editingFavorites = false
    @State private var inboxCount = 0
    @State private var notice: String?

    private let grid = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.homePath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    searchButton
                    quickActions
                    favoritesSection
                    if showRecents { recentsSection }
                    activitySection
                    categoriesSection
                }
                .padding()
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("NexUtility")
            .navigationDestination(for: ToolRoute.self) { ToolHostView(toolID: $0.id) }
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .history: HistoryView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { router.showHistory() } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { router.showInbox() } label: {
                        Label("Inbox", systemImage: inboxCount > 0 ? "tray.full" : "tray")
                    }
                    .badge(inboxCount)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                let added = urls.filter { (try? Inbox.add($0)) != nil }.count
                notice = "\(added) file\(added == 1 ? "" : "s") added to the Inbox"
                refreshInbox()
            }
            .sheet(isPresented: $editingFavorites) { FavoritesEditor() }
            .onAppear(perform: refreshInbox)
            .onChange(of: router.showingInbox) { refreshInbox() }
            .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("OK") { notice = nil }
                Button("Open Inbox") { router.showInbox() }
            }
        }
    }

    private func refreshInbox() { inboxCount = Inbox.items().count }

    private var searchButton: some View {
        Button { router.tab = .search } label: {
            HStack {
                Image(systemName: "magnifyingglass")
                Text(ToolRegistry.shared.all.count == 1 ? "Search tools and settings"
                     : "Search \(ToolRegistry.shared.all.count) tools and settings")
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(12)
            .background(.fill.tertiary, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var quickActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                QuickAction(title: "Paste", symbol: "doc.on.clipboard") {
                    if let text = Clipboard.string, !text.isEmpty, (try? Inbox.add(text: text, name: "Clipboard")) != nil {
                        notice = "Clipboard text saved to the Inbox"
                        refreshInbox()
                    } else {
                        notice = "The clipboard has no text"
                    }
                }
                QuickAction(title: "Import Files", symbol: "square.and.arrow.down") { importing = true }
                QuickAction(title: "Inbox", symbol: "tray", badge: inboxCount) { router.showInbox() }
                QuickAction(title: "Files", symbol: "folder") { router.tab = .files }
            }
        }
    }

    @ViewBuilder private var favoritesSection: some View {
        let favorites = library.favoriteIDs.compactMap { ToolRegistry.shared.tool(id: $0)?.info }
        SectionHeader("Favorites", action: favorites.count > 1 ? ("Edit", { editingFavorites = true }) : nil)
        if favorites.isEmpty {
            Label("Tap the star in any tool to pin it here.", systemImage: "star")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 16))
        } else {
            LazyVGrid(columns: grid, spacing: 12) {
                ForEach(favorites) { info in
                    NavigationLink(value: ToolRoute(id: info.id)) { ToolCard(info) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Remove from Favorites", systemImage: "star.slash") { library.toggleFavorite(info.id) }
                        }
                        .draggable(info.id)
                        .dropDestination(for: String.self) { ids, _ in
                            guard let moved = ids.first else { return false }
                            var order = library.favoriteIDs
                            guard let from = order.firstIndex(of: moved), let to = order.firstIndex(of: info.id) else { return false }
                            order.remove(at: from)
                            order.insert(moved, at: to)
                            library.reorderFavorites(order)
                            return true
                        }
                }
            }
        }
    }

    @ViewBuilder private var recentsSection: some View {
        let recents = library.recentIDs.prefix(12).compactMap { ToolRegistry.shared.tool(id: $0)?.info }
        if !recents.isEmpty {
            SectionHeader("Recent Tools")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(recents) { info in
                        NavigationLink(value: ToolRoute(id: info.id)) { ToolCard(info).frame(width: 150) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder private var activitySection: some View {
        let items = Array(library.historyNewestFirst.prefix(4))
        if !items.isEmpty {
            SectionHeader("Recent Activity", action: ("See All", { router.showHistory() }))
            VStack(spacing: 0) {
                ForEach(items) { record in
                    NavigationLink(value: ToolRoute(id: record.toolID)) { HistoryRow(record: record) }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                    if record.id != items.last?.id { Divider().padding(.leading, 56) }
                }
            }
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private var categoriesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("Browse")
            LazyVGrid(columns: grid, spacing: 12) {
                ForEach(ToolCategory.allCases) { category in
                    Button { router.open(category: category) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            ToolIcon(symbol: category.symbol, tint: category.tint, size: 38)
                            Text(category.title).font(.subheadline.weight(.semibold))
                            Text(category.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                        .padding(12)
                        .background(category.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

enum HomeRoute: Hashable { case history }

struct SectionHeader: View {
    let title: String
    let action: (String, () -> Void)?
    init(_ title: String, action: (String, () -> Void)? = nil) { self.title = title; self.action = action }
    var body: some View {
        HStack {
            Text(title).font(.title3.weight(.bold))
            Spacer()
            if let action { Button(action.0, action: action.1).font(.subheadline) }
        }
    }
}

struct QuickAction: View {
    let title: String
    let symbol: String
    var badge: Int = 0
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text("\(badge)").font(.caption2.bold()).padding(4).background(.red, in: Circle())
                            .foregroundStyle(.white).offset(x: 6, y: -6)
                    }
                }
        }
        .buttonStyle(.glass)
    }
}

/// Reorder or remove favorites.
struct FavoritesEditor: View {
    @Environment(LibraryStores.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var ids: [String] = []

    var body: some View {
        NavigationStack {
            List {
                ForEach(ids, id: \.self) { id in
                    if let info = ToolRegistry.shared.tool(id: id)?.info { ToolRow(info) } else { Text(id) }
                }
                .onMove { ids.move(fromOffsets: $0, toOffset: $1); library.reorderFavorites(ids) }
                .onDelete { offsets in
                    for i in offsets { library.toggleFavorite(ids[i]) }
                    ids.remove(atOffsets: offsets)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Favorites")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { ids = library.favoriteIDs }
        }
    }
}
