import SwiftUI
import QuickLook
import NexCore
import NexUI

/// Archives › Large File Finder.
public enum LargeFilesTool {
    public static let id = "archives.large-files"
    public static let info = ToolInfo(
        id: id,
        title: "Large File Finder",
        subtitle: "List the biggest files in a folder so you can share, compress or delete them",
        symbol: "externaldrive.badge.exclamationmark",
        category: .archives,
        keywords: ["large files", "big files", "biggest", "space", "storage", "free space", "clean up", "size"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { LargeFilesToolView() } }
}

struct LargeFilesToolView: View {
    @State private var folders: [URL] = []
    @State private var files: [FolderScan.File] = []
    @State private var options = LargeFilesOperation.Options()
    @State private var scanned = false
    @State private var deleting: FolderScan.File?
    @State private var preview: URL?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: "Find Large Files", canRun: !folders.isEmpty, run: { await scan() }) {
            FolderPickerButton("Add Folder") { u in if !folders.contains(u) { folders.append(u) } }
            Button { if !folders.contains(NexPaths.documents) { folders.append(NexPaths.documents) } } label: {
                Label("Add NexUtility Files", systemImage: "internaldrive")
            }
            ForEach(folders, id: \.self) { Label($0 == NexPaths.documents ? "NexUtility Files" : $0.lastPathComponent, systemImage: "folder") }
                .onDelete { folders.remove(atOffsets: $0) }
        } options: {
            Picker("At Least", selection: $options.minimumSize) {
                Text("1 MB").tag(Int64(1_000_000))
                Text("10 MB").tag(Int64(10_000_000))
                Text("50 MB").tag(Int64(50_000_000))
                Text("100 MB").tag(Int64(100_000_000))
                Text("500 MB").tag(Int64(500_000_000))
                Text("1 GB").tag(Int64(1_000_000_000))
            }
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: LargeFilesTool.id)
            if scanned {
                if files.isEmpty {
                    Text("No files that big.").foregroundStyle(.secondary)
                } else {
                    Text("\(files.count) files · \(ByteFormat.string(files.reduce(0) { $0 + $1.size }))").font(.subheadline.weight(.semibold))
                }
                ForEach(files) { f in
                    HStack {
                        Image(systemName: f.kind.symbol).foregroundStyle(.secondary).frame(width: 26)
                        VStack(alignment: .leading) {
                            Text(f.url.lastPathComponent).lineLimit(1)
                            Text(f.url.deletingLastPathComponent().lastPathComponent).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(ByteFormat.string(f.size)).font(.callout.monospacedDigit())
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { preview = f.url }
                    .contextMenu {
                        ShareLink(item: f.url) { Label("Share", systemImage: "square.and.arrow.up") }
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = f }
                    }
                }
            } else if error == nil {
                Text("Add a folder, then Find Large Files.").foregroundStyle(.secondary)
            }
        }
        .quickLookPreview($preview)
        .confirmationDialog("Delete \(deleting?.url.lastPathComponent ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let f = deleting {
                    FileAccess.accessing(folders) {
                        if (try? FileManager.default.trashItem(at: f.url, resultingItemURL: nil)) == nil { try? FileManager.default.removeItem(at: f.url) }
                    }
                    files.removeAll { $0.url == f.url && !FileManager.default.fileExists(atPath: f.url.path) }
                }
                deleting = nil
            }
        }
        .onAppear { if folders.isEmpty, DemoMode.isActive { folders = [NexPaths.documents] } }
    }

    private func scan() async {
        error = nil
        do {
            files = try await JobRunner.shared.run(LargeFilesOperation(folders: folders), options: options, title: "Find large files") { fs in
                JobSummary("\(fs.count) large files")
            }
            scanned = true
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
