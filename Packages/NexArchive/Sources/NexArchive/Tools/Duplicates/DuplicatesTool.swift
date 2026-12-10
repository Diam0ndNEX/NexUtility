import SwiftUI
import NexCore
import NexUI

/// Archives › Duplicate Finder.
public enum DuplicatesTool {
    public static let id = "archives.duplicates"
    public static let info = ToolInfo(
        id: id,
        title: "Duplicate Finder",
        subtitle: "Find files with identical content in folders and free the space",
        symbol: "doc.on.doc",
        category: .archives,
        keywords: ["duplicate", "duplicates", "same files", "copies", "clean up", "free space", "dedupe", "identical"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { DuplicatesToolView() } }
}

struct DuplicatesToolView: View {
    @State private var folders: [URL] = []
    @State private var groups: [DuplicatesOperation.Group] = []
    @State private var selected = Set<URL>()
    @State private var scanned = false
    @State private var confirmDelete = false
    @State private var error: String?
    @State private var options = DuplicatesOperation.Options()

    var body: some View {
        ToolScreen(runTitle: "Find Duplicates", canRun: !folders.isEmpty, run: { await scan() }) {
            FolderPickerButton("Add Folder") { u in if !folders.contains(u) { folders.append(u) } }
            Button { if !folders.contains(NexPaths.documents) { folders.append(NexPaths.documents) } } label: {
                Label("Add NexUtility Files", systemImage: "internaldrive")
            }
            ForEach(folders, id: \.self) { Label($0 == NexPaths.documents ? "NexUtility Files" : $0.lastPathComponent, systemImage: "folder") }
                .onDelete { folders.remove(atOffsets: $0) }
        } options: {
            Picker("Ignore Smaller Than", selection: $options.minimumSize) {
                Text("Nothing").tag(Int64(1))
                Text("100 KB").tag(Int64(100_000))
                Text("1 MB").tag(Int64(1_000_000))
                Text("10 MB").tag(Int64(10_000_000))
            }
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: DuplicatesTool.id)
            if scanned {
                if groups.isEmpty {
                    Label("No duplicates found", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Text("\(groups.count) groups · \(ByteFormat.string(groups.reduce(0) { $0 + $1.wasted })) can be freed").font(.subheadline.weight(.semibold))
                    HStack {
                        Button("Select All But Oldest") {
                            selected = Set(groups.flatMap { $0.files.dropFirst().map(\.url) })
                        }
                        Spacer()
                        Button("Delete \(selected.count)", role: .destructive) { confirmDelete = true }.disabled(selected.isEmpty)
                    }
                    .buttonStyle(.borderless)
                    ForEach(groups) { g in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(g.files.count) × \(ByteFormat.string(g.size))").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(g.files) { f in
                                Button {
                                    if selected.contains(f.url) { selected.remove(f.url) } else { selected.insert(f.url) }
                                } label: {
                                    HStack {
                                        Image(systemName: selected.contains(f.url) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(selected.contains(f.url) ? Color.red : Color.secondary)
                                        VStack(alignment: .leading) {
                                            Text(f.url.lastPathComponent).lineLimit(1)
                                            Text(f.url.deletingLastPathComponent().lastPathComponent + " · " + f.modified.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            } else if error == nil {
                Text("Add folders from Files or iCloud Drive, then Find Duplicates. Files are compared by content, not name.")
                    .foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Delete \(selected.count) file\(selected.count == 1 ? "" : "s")?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
        } message: { Text("Files in iCloud Drive go to Recently Deleted in Files. Others can't be restored.") }
        .onAppear { if folders.isEmpty, DemoMode.isActive { folders = [DemoSamples.sourceFolder()] } }
    }

    private func scan() async {
        error = nil
        selected = []
        do {
            groups = try await JobRunner.shared.run(DuplicatesOperation(folders: folders), options: options, title: "Find duplicates") { gs in
                JobSummary("\(gs.count) duplicate groups")
            }
            scanned = true
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete() {
        var failed = 0
        FileAccess.accessing(folders) {
            for url in selected {
                do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch {
                    do { try FileManager.default.removeItem(at: url) } catch { failed += 1 }
                }
            }
        }
        groups = groups.compactMap { g in
            let left = g.files.filter { !selected.contains($0.url) || FileManager.default.fileExists(atPath: $0.url.path) }
            return left.count > 1 ? DuplicatesOperation.Group(hash: g.hash, size: g.size, files: left) : nil
        }
        selected = []
        error = failed > 0 ? "\(failed) file(s) couldn't be deleted." : nil
        Haptics.success()
    }
}
