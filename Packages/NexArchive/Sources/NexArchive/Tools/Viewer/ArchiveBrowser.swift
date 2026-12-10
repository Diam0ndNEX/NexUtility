import SwiftUI
import QuickLook
import NexCore
import NexUI

/// A file or folder inside an archive, as the browser shows it.
public struct ArchiveNode: Identifiable, Hashable, Sendable {
    public let id: String
    public let path: String
    public let name: String
    public let isFolder: Bool
    public var size: UInt64
    public var count: Int
    public let entry: ArchiveEntry?
}

/// Turns a flat entry list into folders (adds folders that archives often leave out).
public enum ArchiveTree {
    /// Children of every folder path ("" = root), folders first, then by name.
    public static func build(_ entries: [ArchiveEntry]) -> [String: [ArchiveNode]] {
        var folderInfo: [String: (size: UInt64, count: Int, entry: ArchiveEntry?)] = [:]
        var folderChildren: [String: Set<String>] = [:]
        var files: [String: [ArchiveNode]] = [:]
        for e in entries {
            let comps = e.cleanPath.split(separator: "/").map(String.init).filter { $0 != "." }
            guard !comps.isEmpty else { continue }
            let folderDepth = e.isFolder ? comps.count : comps.count - 1
            var parent = ""
            for i in 0..<folderDepth {
                let p = comps[0...i].joined(separator: "/")
                folderChildren[parent, default: []].insert(p)
                var info = folderInfo[p] ?? (0, 0, nil)
                if !e.isFolder { info.size += e.size; info.count += 1 }
                if e.isFolder && i == folderDepth - 1 { info.entry = e }
                folderInfo[p] = info
                parent = p
            }
            if !e.isFolder {
                let path = comps.joined(separator: "/")
                files[parent, default: []].append(ArchiveNode(id: "\(path)#\(e.index)", path: path, name: comps.last ?? path,
                                                              isFolder: false, size: e.size, count: 1, entry: e))
            }
        }
        var out: [String: [ArchiveNode]] = [:]
        let parents = Set(folderChildren.keys).union(files.keys)
        for parent in parents {
            let folders = (folderChildren[parent] ?? []).map { p -> ArchiveNode in
                let info = folderInfo[p] ?? (0, 0, nil)
                return ArchiveNode(id: p + "/", path: p, name: p.split(separator: "/").last.map(String.init) ?? p, isFolder: true,
                                   size: info.size, count: info.count, entry: info.entry)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let fs = (files[parent] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            out[parent] = folders + fs
        }
        if out[""] == nil { out[""] = [] }
        return out
    }

    /// Entry indices of the nodes (folders include everything inside them).
    public static func indices(of nodes: [ArchiveNode], in entries: [ArchiveEntry]) -> [Int] {
        var out = Set<Int>()
        for n in nodes {
            if n.isFolder {
                let prefix = n.path + "/"
                for e in entries where e.cleanPath == n.path || e.cleanPath.hasPrefix(prefix) { out.insert(e.index) }
            } else if let e = n.entry {
                out.insert(e.index)
            }
        }
        return out.sorted()
    }
}

/// State shared by every folder level of one open archive.
@MainActor
@Observable
final class ArchiveBrowserModel {
    let volumes: [URL]
    var entries: [ArchiveEntry] = []
    var tree: [String: [ArchiveNode]] = [:]
    var loading = false
    var loaded = false
    var error: String?
    var askPassword = false
    var wrongPassword = false
    var password: String?
    var encoding: NameEncoding = .auto
    var busy: String?
    var message: String?
    var previewURL: URL?
    var nested: URL?
    var extracted: [URL] = []
    private let cache: URL

    init(volumes: [URL]) {
        self.volumes = volumes
        cache = FileManager.default.temporaryDirectory.appendingPathComponent("ArchivePreview/\(UUID().uuidString)", isDirectory: true)
    }

    var name: String { volumes.first?.lastPathComponent ?? "Archive" }
    var fileEntries: [ArchiveEntry] { entries.filter { !$0.isFolder } }
    var totalSize: UInt64 { fileEntries.reduce(0) { $0 + $1.size } }
    var packedSize: UInt64 { volumes.reduce(0) { $0 + CreateOperation.size(of: $1) } }
    var isEncrypted: Bool { entries.contains(where: \.isEncrypted) }

    func load() async {
        guard !loading else { return }
        loading = true
        error = nil
        let volumes = self.volumes, password = self.password, charset = self.encoding.rawValue
        do {
            let list = try await Task.detached(priority: .userInitiated) {
                try FileAccess.accessing(volumes) { () throws -> [ArchiveEntry] in
                    for v in volumes { try FileAccess.prepareForReading(v) }
                    return try ArchiveEngine.list(volumes, password: password, charset: charset)
                }
            }.value
            entries = list
            tree = ArchiveTree.build(list)
            loaded = true
        } catch let e as ArchiveError where e.isPasswordProblem {
            wrongPassword = e == .wrongPassword || password != nil
            askPassword = true
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    /// Extracts one entry into a private cache (for Quick Look, or to open an archive inside the archive).
    func extractForViewing(_ entry: ArchiveEntry) async -> URL? {
        if entry.isEncrypted, (password ?? "").isEmpty {
            wrongPassword = false
            askPassword = true
            return nil
        }
        busy = "Opening \(entry.name)…"
        defer { busy = nil }
        let volumes = self.volumes, password = self.password, charset = self.encoding.rawValue
        let dir = cache.appendingPathComponent("\(entry.index)", isDirectory: true)
        do {
            return try await Task.detached(priority: .userInitiated) { () throws -> URL? in
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var s = EngineExtractSettings()
                s.flatten = true
                s.existing = .replace
                s.indices = [entry.index]
                s.maxRatio = 2000
                let (reports, _) = try FileAccess.accessing(volumes) {
                    try ArchiveEngine.extract(volumes, password: password, charset: charset, to: dir, settings: s)
                }
                return reports.first(where: { $0.outcome == .ok && $0.output != nil })?.output
            }.value
        } catch let e as ArchiveError where e.isPasswordProblem {
            wrongPassword = e == .wrongPassword || password != nil
            askPassword = true
        } catch {
            message = error.localizedDescription
        }
        return nil
    }

    func open(_ node: ArchiveNode) async {
        guard let entry = node.entry, !node.isFolder else { return }
        guard let url = await extractForViewing(entry) else { return }
        if ArchiveFiles.isArchive(url) { nested = url } else { previewURL = url }
    }

    /// Extracts entries (nil = all) to NexUtility Output, as a job.
    func extract(indices: [Int]?, stripPrefix: String?) async {
        let op = ExtractOperation(archives: [volumes], password: password, indices: indices, stripPrefix: stripPrefix)
        var options = OptionsStore.load("extract", ExtractOperation.Options())
        options.encoding = encoding
        options.deleteArchive = false
        if indices != nil { options.folderRule = .always }
        message = nil
        do {
            let r = try await JobRunner.shared.run(op, options: options, title: "Extract from \(name)",
                                                   background: packedSize > 200_000_000) { r in
                JobSummary("Extracted \(r.fileCount) files", outputs: r.outputs)
            }
            extracted = r.outputs
            message = "Extracted \(r.fileCount) file\(r.fileCount == 1 ? "" : "s") to NexUtility Output"
                + (r.problems.isEmpty ? "." : ", \(r.problems.count) with problems.")
            Haptics.success()
        } catch let e as ArchiveError where e.isPasswordProblem {
            wrongPassword = e == .wrongPassword || password != nil
            askPassword = true
        } catch is CancellationError {
        } catch {
            message = error.localizedDescription
            Haptics.error()
        }
    }

    deinit { try? FileManager.default.removeItem(at: cache) }
}

/// Browses an archive like a folder: preview files with Quick Look, open archives inside it, extract a
/// selection or everything.
struct ArchiveBrowserView: View {
    @State private var model: ArchiveBrowserModel
    init(volumes: [URL]) { _model = State(initialValue: ArchiveBrowserModel(volumes: volumes)) }

    var body: some View {
        ArchiveFolderView(model: model, path: "")
            .task { if !model.loaded { await model.load() } }
    }
}

struct ArchiveFolderView: View {
    @Bindable var model: ArchiveBrowserModel
    let path: String
    @State private var query = ""
    @State private var selection = Set<String>()
    @State private var editMode: EditMode = .inactive

    private var nodes: [ArchiveNode] {
        if query.isEmpty { return model.tree[path] ?? [] }
        let prefix = path.isEmpty ? "" : path + "/"
        return model.entries.filter { !$0.isFolder && $0.cleanPath.hasPrefix(prefix) && $0.name.localizedCaseInsensitiveContains(query) }
            .prefix(500)
            .map { ArchiveNode(id: "\($0.cleanPath)#\($0.index)", path: $0.cleanPath, name: $0.name, isFolder: false,
                               size: $0.size, count: 1, entry: $0) }
    }

    var body: some View {
        List(selection: $selection) {
            if path.isEmpty, model.loaded, query.isEmpty { infoSection }
            if let busy = model.busy { Label(busy, systemImage: "hourglass") }
            if let m = model.message { Text(m).font(.footnote) }
            if !model.extracted.isEmpty, path.isEmpty { ResultFilesView(model.extracted) }
            ToolJobProgress(toolID: ExtractTool.id)
            ForEach(nodes) { node in row(node).tag(node.id) }
        }
        .environment(\.editMode, $editMode)
        .overlay {
            if model.loading {
                ProgressView("Reading \(model.name)…")
            } else if let e = model.error {
                ContentUnavailableView { Label("Can't Open", systemImage: "exclamationmark.triangle") } description: { Text(e) } actions: {
                    Menu("Name Encoding") {
                        ForEach(NameEncoding.allCases) { enc in Button(enc.title) { model.encoding = enc; Task { await model.load() } } }
                    }
                }
            } else if model.loaded, nodes.isEmpty {
                if query.isEmpty { ContentUnavailableView("Empty", systemImage: "archivebox") } else { ContentUnavailableView.search(text: query) }
            }
        }
        .searchable(text: $query, prompt: "Search in archive")
        .navigationTitle(path.isEmpty ? model.name : String(path.split(separator: "/").last ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($model.previewURL)
        .navigationDestination(item: $model.nested) { url in ArchiveBrowserView(volumes: [url]) }
        .toolbar { toolbar }
        .passwordPrompt(isPresented: $model.askPassword, wrong: model.wrongPassword) { pw in
            model.password = pw
            if !model.loaded { Task { await model.load() } }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if editMode == .active {
                Button("Done") { editMode = .inactive; selection = [] }
            } else {
                Menu {
                    Button("Extract All", systemImage: "arrow.down.doc") { Task { await model.extract(indices: nil, stripPrefix: nil) } }
                    if !path.isEmpty {
                        Button("Extract This Folder", systemImage: "folder") {
                            let idx = ArchiveTree.indices(of: model.tree[path] ?? [], in: model.entries)
                            Task { await model.extract(indices: idx, stripPrefix: path) }
                        }
                    }
                    Button("Select", systemImage: "checkmark.circle") { editMode = .active }
                    Picker("Name Encoding", selection: $model.encoding) {
                        ForEach(NameEncoding.allCases) { Text($0.title).tag($0) }
                    }
                } label: { Label("Actions", systemImage: "ellipsis.circle") }
                .disabled(!model.loaded)
            }
        }
        if editMode == .active {
            ToolbarItem(placement: .bottomBar) {
                Button("Extract \(selection.count) Selected") {
                    let chosen = (model.tree[path] ?? []).filter { selection.contains($0.id) }
                    let idx = ArchiveTree.indices(of: chosen, in: model.entries)
                    editMode = .inactive
                    selection = []
                    Task { await model.extract(indices: idx, stripPrefix: path) }
                }
                .disabled(selection.isEmpty)
            }
        }
    }

    @ViewBuilder private var infoSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(model.fileEntries.count) files · \(ByteFormat.string(Int64(clamping: model.totalSize)))").font(.subheadline.weight(.semibold))
                    Text("\(ByteFormat.string(Int64(clamping: model.packedSize))) packed"
                         + (model.totalSize > 0 ? " (\(Int((Double(model.packedSize) / Double(model.totalSize) * 100).rounded()))%)" : "")
                         + (model.volumes.count > 1 ? " · \(model.volumes.count) parts" : "")
                         + " · \(ArchiveEngine.engineName(for: model.volumes[0]))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.isEncrypted { Image(systemName: "lock.fill").foregroundStyle(.orange).accessibilityLabel("Encrypted") }
            }
        }
    }

    @ViewBuilder private func row(_ node: ArchiveNode) -> some View {
        if node.isFolder {
            NavigationLink { ArchiveFolderView(model: model, path: node.path) } label: { nodeLabel(node) }
        } else {
            Button { Task { await model.open(node) } } label: { nodeLabel(node) }
                .foregroundStyle(.primary)
                .contextMenu {
                    Button("Quick Look", systemImage: "eye") { Task { await model.open(node) } }
                    Button("Extract", systemImage: "arrow.down.doc") {
                        if let e = node.entry { Task { await model.extract(indices: [e.index], stripPrefix: path) } }
                    }
                }
        }
    }

    private func nodeLabel(_ node: ArchiveNode) -> some View {
        HStack(spacing: 12) {
            Image(systemName: node.isFolder ? "folder.fill" : (ArchiveFiles.isArchive(URL(fileURLWithPath: node.name)) ? "archivebox" : "doc"))
                .font(.title3)
                .foregroundStyle(node.isFolder ? Color.accentColor : .secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(node.name).lineLimit(1)
                Text(detail(node)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if node.entry?.isEncrypted == true { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }

    private func detail(_ node: ArchiveNode) -> String {
        if node.isFolder { return "\(node.count) file\(node.count == 1 ? "" : "s") · \(ByteFormat.string(Int64(clamping: node.size)))" }
        var parts = [ByteFormat.string(Int64(clamping: node.size))]
        if !query.isEmpty { parts.append(node.path) } else if let d = node.entry?.modified {
            parts.append(d.formatted(date: .abbreviated, time: .shortened))
        }
        if node.entry?.isSymlink == true { parts.append("link") }
        return parts.joined(separator: " · ")
    }
}

/// Archives › Archive Viewer: open an archive like a folder.
public enum ViewerTool {
    public static let id = "archives.viewer"
    public static let info = ToolInfo(
        id: id,
        title: "Archive Viewer",
        subtitle: "Browse an archive like a folder, preview files and extract only what you need",
        symbol: "list.bullet.indent",
        category: .archives,
        keywords: ["browse", "open", "preview", "contents", "list", "zip", "rar", "7z", "tar", "quick look", "nested", "single file"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ViewerToolView() } }
}

struct ViewerToolView: View {
    @State private var archives: [[URL]] = []
    var body: some View {
        Group {
            if let set = archives.first {
                ArchiveBrowserView(volumes: set)
                    .id(set)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            FilePickerButton("Open", types: [.item], multiple: true) { archives = ArchiveFiles.group($0) }
                        }
                    }
            } else {
                ContentUnavailableView {
                    Label("Open an Archive", systemImage: "archivebox")
                } description: {
                    Text("Browse zip, rar, 7z, tar, iso and more without extracting everything. Select every part of a multi-part archive together.")
                } actions: {
                    FilePickerButton("Choose Archive", types: [.item], multiple: true) { archives = ArchiveFiles.group($0) }
                        .buttonStyle(.borderedProminent)
                }
                .acceptsFileDrops { archives = ArchiveFiles.group($0) }
            }
        }
        .onAppear { if archives.isEmpty, let demo = DemoSamples.archive() { archives = [[demo]] } }
    }
}
