import SwiftUI
import QuickLook
import NexCore
import NexUI

/// The 100 most recently changed files in NexUtility's folders.
struct RecentFilesView: View {
    @State private var files: [FolderScan.File] = []
    @State private var loaded = false
    @State private var preview: URL?

    var body: some View {
        List(files) { f in
            Button { preview = f.url } label: {
                HStack(spacing: 12) {
                    Image(systemName: f.kind.symbol).font(.title3).foregroundStyle(.secondary).frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.url.lastPathComponent).lineLimit(1)
                        Text("\(f.modified.formatted(.relative(presentation: .named))) · \(ByteFormat.string(f.size)) · \(f.url.deletingLastPathComponent().lastPathComponent)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .foregroundStyle(.primary)
            .contextMenu { ShareLink(item: f.url) { Label("Share", systemImage: "square.and.arrow.up") } }
        }
        .overlay {
            if !loaded { ProgressView() } else if files.isEmpty { ContentUnavailableView("No Recent Files", systemImage: "clock") }
        }
        .navigationTitle("Recents")
        .quickLookPreview($preview, in: files.map(\.url))
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        files = await Task.detached(priority: .userInitiated) {
            let all = (try? FolderScan.files(in: NexPaths.documents)) ?? []
            return Array(all.sorted { $0.modified > $1.modified }.prefix(100))
        }.value
        loaded = true
    }
}
