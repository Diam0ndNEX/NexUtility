import SwiftUI
import QuickLook
import NexCore
import NexUI

/// Everything that arrived from the share sheet, Open In, Paste or Import.
struct InboxView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var items: [URL] = []
    @State private var preview: URL?
    @State private var importing = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(items, id: \.self) { url in
                    Button { preview = url } label: {
                        HStack {
                            Image(systemName: "doc").foregroundStyle(.tint)
                            VStack(alignment: .leading) {
                                Text(url.lastPathComponent).lineLimit(1)
                                Text(details(url)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                        }
                    }
                    .foregroundStyle(.primary)
                    .swipeActions {
                        Button("Delete", role: .destructive) { try? FileManager.default.removeItem(at: url); reload() }
                    }
                }
            }
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView("Inbox is empty", systemImage: "tray",
                                           description: Text("Share files to NexUtility from any app, use Open In, or import them here."))
                }
            }
            .quickLookPreview($preview, in: items)
            .navigationTitle("Inbox")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { importing = true } label: { Label("Import", systemImage: "plus") }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { for u in urls { _ = try? Inbox.add(u) } }
                reload()
            }
            .onAppear { Inbox.collectFromAppGroup(); reload() }
        }
    }

    private func reload() { items = Inbox.items() }

    private func details(_ url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = ByteFormat.string(Int64(v?.fileSize ?? 0))
        let date = v?.contentModificationDate?.formatted(date: .abbreviated, time: .shortened) ?? ""
        return "\(size) · \(date)"
    }
}
