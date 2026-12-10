import SwiftUI
import QuickLook
import UniformTypeIdentifiers
import NexCore
import NexUI

/// The Files tab: NexUtility's own folders (Documents, visible in the Files app too).
/// The archives work extends this browser (archive preview, extract, compress, other locations, storage stats).
public struct FilesBrowserView: View {
    let folder: URL
    @State private var items: [FileItem] = []
    @State private var sort: FileSort = .name
    @State private var preview: URL?
    @State private var importing = false
    @State private var newFolderName = ""
    @State private var askingNewFolder = false
    @State private var renaming: FileItem?
    @State private var renameText = ""
    @State private var deleting: FileItem?
    @State private var query = ""

    public init(folder: URL = NexPaths.documents) { self.folder = folder }

    public var body: some View {
        let shown = items.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        List {
            ForEach(shown) { item in
                if item.isFolder {
                    NavigationLink { FilesBrowserView(folder: item.url) } label: { FileRow(item: item) }
                        .contextMenu { menu(for: item) }
                } else {
                    Button { preview = item.url } label: { FileRow(item: item) }
                        .foregroundStyle(.primary)
                        .contextMenu { menu(for: item) }
                        .draggable(item.url)
                }
            }
            .onDelete { offsets in
                if let i = offsets.first { deleting = shown[i] }
            }
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("Empty Folder", systemImage: "folder",
                                       description: Text("Import files or save tool results here."))
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "Search this folder")
        .refreshable { reload() }
        .navigationTitle(folder.standardizedFileURL == NexPaths.documents.standardizedFileURL ? "Files" : folder.lastPathComponent)
        .quickLookPreview($preview, in: shown.filter { !$0.isFolder }.map(\.url))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Import Files", systemImage: "square.and.arrow.down") { importing = true }
                    Button("New Folder", systemImage: "folder.badge.plus") { newFolderName = ""; askingNewFolder = true }
                    Picker("Sort By", selection: $sort) {
                        ForEach(FileSort.allCases) { Text($0.title).tag($0) }
                    }
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                SecurityScoped.access(url) {
                    _ = try? FileManager.default.copyItem(at: url, to: NexPaths.uniqueURL(in: folder, fileName: url.lastPathComponent))
                }
            }
            reload()
        }
        .acceptsFileDrops { urls in
            for url in urls {
                SecurityScoped.access(url) {
                    _ = try? FileManager.default.copyItem(at: url, to: NexPaths.uniqueURL(in: folder, fileName: url.lastPathComponent))
                }
            }
            reload()
        }
        .alert("New Folder", isPresented: $askingNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") {
                let name = newFolderName.trimmingCharacters(in: .whitespaces)
                guard FileOps.isValidName(name) else { return }
                try? FileManager.default.createDirectory(at: NexPaths.uniqueURL(in: folder, fileName: name), withIntermediateDirectories: false)
                reload()
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let item = renaming { try? FileOps.rename(item.url, to: renameText) }
                renaming = nil
                reload()
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let item = deleting { try? FileManager.default.removeItem(at: item.url) }
                deleting = nil
                reload()
            }
        } message: {
            Text("This can't be undone.")
        }
        .onAppear(perform: reload)
        .onChange(of: sort) { reload() }
    }

    @ViewBuilder private func menu(for item: FileItem) -> some View {
        if !item.isFolder { ShareLink(item: item.url) { Label("Share", systemImage: "square.and.arrow.up") } }
        Button("Rename", systemImage: "pencil") { renameText = item.name; renaming = item }
        Button("Duplicate", systemImage: "plus.square.on.square") {
            _ = try? FileManager.default.copyItem(at: item.url, to: NexPaths.uniqueURL(in: folder, fileName: item.name))
            reload()
        }
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = item }
    }

    private func reload() { items = FileOps.list(folder, sort: sort) }
}

public enum FileSort: String, CaseIterable, Identifiable, Sendable {
    case name, date, size, kind
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

public struct FileItem: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    public let isFolder: Bool
    public let size: Int64
    public let modified: Date
    public let typeIdentifier: String?
}

public enum FileOps {
    public static func list(_ folder: URL, sort: FileSort) -> [FileItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .typeIdentifierKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        let items = urls.map { url -> FileItem in
            let v = try? url.resourceValues(forKeys: Set(keys))
            return FileItem(url: url, name: url.lastPathComponent, isFolder: v?.isDirectory ?? false,
                            size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate ?? .distantPast,
                            typeIdentifier: v?.typeIdentifier)
        }
        return items.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            switch sort {
            case .name: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .date: return a.modified > b.modified
            case .size: return a.size > b.size
            case .kind:
                let ea = (a.name as NSString).pathExtension.lowercased(), eb = (b.name as NSString).pathExtension.lowercased()
                return ea == eb ? a.name.localizedStandardCompare(b.name) == .orderedAscending : ea < eb
            }
        }
    }

    /// No empty names, no slashes, no leading dot, no ":" (Files shows it as "/").
    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains(":") && !name.hasPrefix(".") && name.count <= 255
    }

    public static func rename(_ url: URL, to newName: String) throws {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard isValidName(name) else { throw JobFailure("That name can't be used.") }
        let dest = url.deletingLastPathComponent().appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: dest.path) else { throw JobFailure("A file with that name already exists.") }
        try FileManager.default.moveItem(at: url, to: dest)
    }
}

struct FileRow: View {
    let item: FileItem
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(item.isFolder ? Color.accentColor : .secondary)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                Text(item.isFolder ? item.modified.formatted(date: .abbreviated, time: .omitted)
                     : "\(ByteFormat.string(item.size)) · \(item.modified.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        if item.isFolder { return "folder.fill" }
        guard let t = item.typeIdentifier.flatMap(UTType.init) else { return "doc" }
        if t.conforms(to: .image) { return "photo" }
        if t.conforms(to: .movie) { return "film" }
        if t.conforms(to: .audio) { return "waveform" }
        if t.conforms(to: .pdf) { return "doc.richtext" }
        if t.conforms(to: .archive) { return "archivebox" }
        if t.conforms(to: .sourceCode) || t.conforms(to: .json) { return "chevron.left.forwardslash.chevron.right" }
        if t.conforms(to: .text) { return "doc.text" }
        return "doc"
    }
}
