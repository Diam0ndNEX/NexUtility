import SwiftUI
import NexCore
import NexUI

/// Archives › Storage Stats.
public enum StorageTool {
    public static let id = "archives.storage"
    public static let info = ToolInfo(
        id: id,
        title: "Storage Stats",
        subtitle: "See what fills a folder by kind of file, and how much space the device has left",
        symbol: "chart.pie",
        category: .archives,
        keywords: ["storage", "space", "disk", "usage", "free space", "folder size", "statistics", "breakdown"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { StorageStatsView() } }
}

struct StorageStatsView: View {
    var initialFolder: URL?
    @State private var folder: URL = NexPaths.documents
    @State private var stats: StorageStats?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                FolderPickerButton("Choose Folder") { u in folder = u; Task { await load() } }
                Label(folder == NexPaths.documents ? "NexUtility Files" : folder.lastPathComponent, systemImage: "folder").lineLimit(1)
            }
            if let error { Section { ErrorText(error) } }
            if let s = stats {
                if let free = s.deviceFree, let total = s.deviceTotal, total > 0 {
                    Section("Device") {
                        Gauge(value: Double(total - free), in: 0...Double(total)) {
                            Text("Used")
                        } currentValueLabel: {
                            Text("\(ByteFormat.string(free)) free of \(ByteFormat.string(total))")
                        }
                        .tint(Color.accentColor)
                    }
                }
                Section("\(s.fileCount) files · \(ByteFormat.string(s.total))") {
                    ForEach(s.slices) { slice in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(slice.kind.title, systemImage: slice.kind.symbol)
                                Spacer()
                                Text("\(ByteFormat.string(slice.bytes)) · \(slice.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            GeometryReader { geo in
                                Capsule().fill(.quaternary)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(Color.accentColor)
                                            .frame(width: max(4, geo.size.width * CGFloat(s.total > 0 ? Double(slice.bytes) / Double(s.total) : 0)))
                                    }
                            }
                            .frame(height: 6)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if !s.largest.isEmpty {
                    Section("Largest Files") {
                        ForEach(s.largest) { f in
                            HStack {
                                Text(f.url.lastPathComponent).lineLimit(1)
                                Spacer()
                                Text(ByteFormat.string(f.size)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .overlay { if loading { ProgressView("Measuring…") } }
        .refreshable { await load() }
        .task {
            if let initialFolder { folder = initialFolder }
            if stats == nil { await load() }
        }
    }

    private func load() async {
        loading = true
        error = nil
        let f = folder
        do {
            stats = try await Task.detached(priority: .userInitiated) {
                try FileAccess.accessing([f]) { try StorageStats.scan(f) }
            }.value
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}
