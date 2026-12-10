import WidgetKit
import SwiftUI
import NexCore

/// Home Screen widget: favorite tools (from the App Group) or the tool groups when no favorites are shared.
/// Also leaves a heartbeat in the App Group so Capability Check can tell the widget really shares data.
@main
struct NexUtilityWidgets: WidgetBundle {
    var body: some Widget {
        FavoritesWidget()
    }
}

struct FavoritesEntry: TimelineEntry {
    let date: Date
    let items: [WidgetSnapshot.Item]
    let shared: Bool
}

struct FavoritesProvider: TimelineProvider {
    func placeholder(in context: Context) -> FavoritesEntry { FavoritesEntry(date: .now, items: Self.categoryItems, shared: false) }

    func getSnapshot(in context: Context, completion: @escaping (FavoritesEntry) -> Void) { completion(entry()) }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FavoritesEntry>) -> Void) {
        completion(Timeline(entries: [entry()], policy: .after(.now.addingTimeInterval(3600))))
    }

    private func entry() -> FavoritesEntry {
        AppGroup.identifier = Entitlements.discoverAppGroup()
        if let dir = AppGroup.container, let data = try? NexJSON.encoder.encode(Date()) {
            try? data.write(to: dir.appendingPathComponent("heartbeat-widget.json"), options: .atomic)
        }
        if let snap = WidgetSnapshot.read(), !snap.favorites.isEmpty {
            return FavoritesEntry(date: .now, items: snap.favorites, shared: true)
        }
        return FavoritesEntry(date: .now, items: Self.categoryItems, shared: false)
    }

    static var categoryItems: [WidgetSnapshot.Item] {
        ToolCategory.allCases.map { WidgetSnapshot.Item(id: "category:\($0.rawValue)", title: $0.shortTitle, symbol: $0.symbol) }
    }
}

struct FavoritesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NexUtilityFavorites", provider: FavoritesProvider()) { entry in
            FavoritesWidgetView(entry: entry)
                .containerBackground(for: .widget) { Color(red: 0.06, green: 0.07, blue: 0.12) }
        }
        .configurationDisplayName("NexUtility")
        .description("Your favorite tools, one tap away.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct FavoritesWidgetView: View {
    let entry: FavoritesEntry
    @Environment(\.widgetFamily) private var family

    private var limit: Int {
        switch family {
        case .systemSmall: 4
        case .systemMedium: 8
        default: 16
        }
    }

    var body: some View {
        let items = Array(entry.items.prefix(limit))
        let columns = family == .systemSmall ? 2 : 4
        VStack(alignment: .leading, spacing: 8) {
            if family != .systemSmall {
                Text(entry.shared ? "Favorites" : "NexUtility").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                ForEach(items) { item in
                    Link(destination: url(for: item)) {
                        VStack(spacing: 4) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 18, weight: .semibold))
                                .frame(width: 40, height: 40)
                                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            if family != .systemSmall {
                                Text(item.title).font(.system(size: 10)).lineLimit(1)
                            }
                        }
                        .foregroundStyle(.white)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func url(for item: WidgetSnapshot.Item) -> URL {
        if item.id.hasPrefix("category:"), let c = ToolCategory(rawValue: String(item.id.dropFirst("category:".count))) {
            return DeepLink.category(c).url
        }
        return DeepLink.tool(item.id).url
    }
}
