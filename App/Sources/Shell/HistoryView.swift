import SwiftUI
import NexCore
import NexUI

/// All jobs (pushed from Home › Recent Activity › See All, or ⌘Y).
struct HistoryView: View {
    @Environment(LibraryStores.self) private var library
    @State private var confirmClear = false

    var body: some View {
        HistoryList(toolID: nil)
            .navigationTitle("History")
            .toolbar {
                if !library.history.records.isEmpty {
                    Button("Clear", role: .destructive) { confirmClear = true }
                }
            }
            .confirmationDialog("Clear all history?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) { library.history.deleteAll() }
            } message: {
                Text("Output files are kept. Only the list of past jobs is removed.")
            }
    }
}

/// Jobs grouped by day; `toolID` nil = every tool.
struct HistoryList: View {
    let toolID: String?
    @Environment(LibraryStores.self) private var library
    @State private var query = ""

    var body: some View {
        let records = (toolID.map { library.history(for: $0) } ?? library.historyNewestFirst).filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.summary.localizedCaseInsensitiveContains(query)
                || (ToolRegistry.shared.tool(id: $0.toolID)?.info.title.localizedCaseInsensitiveContains(query) ?? false)
        }
        let days = Dictionary(grouping: records) { Calendar.current.startOfDay(for: $0.startedAt) }
        List {
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                Section(Self.dayTitle(day)) {
                    ForEach(days[day] ?? []) { record in
                        NavigationLink(value: ToolRoute(id: record.toolID)) { HistoryRow(record: record) }
                            .swipeActions { Button("Delete", role: .destructive) { library.history.delete(id: record.id) } }
                            .contextMenu {
                                let outputs = record.outputs.map(NexPaths.resolve(displayPath:))
                                    .filter { FileManager.default.fileExists(atPath: $0.path) }
                                if !outputs.isEmpty { ShareLink(items: outputs) { Label("Share Output", systemImage: "square.and.arrow.up") } }
                                Button("Delete", systemImage: "trash", role: .destructive) { library.history.delete(id: record.id) }
                            }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search history")
        .overlay {
            if records.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView("No jobs yet", systemImage: "clock",
                                           description: Text("Every job you run shows up here, with its options and outputs."))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }
}

extension HistoryList {
    static func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: day, to: cal.startOfDay(for: Date())).day, days < 7 {
            return day.formatted(.dateTime.weekday(.wide))
        }
        return day.formatted(date: .abbreviated, time: .omitted)
    }
}

struct HistoryRow: View {
    let record: HistoryRecord
    var body: some View {
        HStack(spacing: 12) {
            if let info = ToolRegistry.shared.tool(id: record.toolID)?.info {
                ToolIcon(info)
            } else {
                ToolIcon(symbol: "questionmark", tint: .gray)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(record.title).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(record.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                statusIcon
                Text(record.startedAt, style: .time).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var statusIcon: some View {
        switch record.status {
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .cancelled: Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
        }
    }
}
