import SwiftUI
import QuickLook
import UniformTypeIdentifiers
import NexCore
import NexUI

/// The Files tab: NexUtility's own folders (Documents, visible in the Files app too), plus folders the user
/// adds from iCloud Drive or Files. Archives open like folders; files can be compressed, extracted, renamed in
/// batches and measured.
public struct FilesBrowserView: View {
    let folder: URL
    @State private var items: [FileItem] = []
    @AppStorage("archives.files.sort") private var sortRaw = FileSort.name.rawValue
    @AppStorage(InboxAutoExtract.key) private var autoExtract = false
    @State private var preview: URL?
    @State private var importing = false
    @State private var addingLocation = false
    @State private var locations: [FolderLocation] = []
    @State private var newFolderName = ""
    @State private var askingNewFolder = false
    @State private var renaming: FileItem?
    @State private var renameText = ""
    @State private var deleting: [FileItem] = []
    @State private var query = ""
    @State private var editMode: EditMode = .inactive
    @State private var selection = Set<URL>()
    @State private var compressing: [URL]?
    @State private var batchRenaming: [URL]?
    @State private var banner: String?
    @State private var pendingExtract: (volumes: [URL], folder: URL)?
    @State private var askPassword = false
    @State private var wrongPassword = false
    @State private var lastPassword: String?
    @State private var showStorage = false

    public init(folder: URL = NexPaths.documents) { self.folder = folder }

    private var isRoot: Bool { folder.standardizedFileURL == NexPaths.documents.standardizedFileURL }
    private var sort: FileSort { FileSort(rawValue: sortRaw) ?? .name }

    public var body: some View {
        let shown = items.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        List(selection: $selection) {
            if isRoot, query.isEmpty, editMode == .inactive { placesSection }
            if let banner {
                Section {
                    HStack {
                        Text(banner).font(.footnote)
                        Spacer()
                        Button { self.banner = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                            .accessibilityLabel("Dismiss")
                    }
                }
            }
            if !JobRunner.shared.activeJobs.isEmpty {
                Section {
                    ToolJobProgress(toolID: ExtractTool.id)
                    ToolJobProgress(toolID: CreateTool.id)
                }
            }
            Section {
                ForEach(shown) { item in
                    row(item).tag(item.url)
                }
                .onDelete { offsets in deleting = offsets.map { shown[$0] } }
            }
        }
        .environment(\.editMode, $editMode)
        .overlay {
            if items.isEmpty, !isRoot {
                ContentUnavailableView("Empty Folder", systemImage: "folder",
                                       description: Text("Import files or save tool results here."))
            } else if shown.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "Search this folder")
        .refreshable { reload() }
        .navigationTitle(isRoot ? "Files" : folder.lastPathComponent)
        .quickLookPreview($preview, in: shown.filter { !$0.isFolder && !ArchiveFiles.isArchive($0.url) }.map(\.url))
        .toolbar { toolbar }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            copyIn(urls)
        }
        .background {
            // A second importer needs its own view (one fileImporter per view).
            Color.clear.fileImporter(isPresented: $addingLocation, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let u = urls.first {
                    if !Locations.add(u) { banner = "That folder can't be added." }
                    locations = Locations.all()
                }
            }
        }
        .acceptsFileDrops { copyIn($0) }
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
                if let item = renaming {
                    do { try FileOps.rename(item.url, to: renameText) } catch { banner = error.localizedDescription }
                }
                renaming = nil
                reload()
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(deleting.count == 1 ? "Delete \(deleting[0].name)?" : "Delete \(deleting.count) items?",
                            isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                for item in deleting { try? FileManager.default.removeItem(at: item.url) }
                deleting = []
                selection = []
                editMode = .inactive
                reload()
            }
        } message: {
            Text("This can't be undone.")
        }
        .sheet(isPresented: Binding(get: { compressing != nil }, set: { if !$0 { compressing = nil; reload() } })) {
            NavigationStack {
                CreateToolView(initial: compressing ?? [], folder: folder)
                    .navigationTitle("Compress")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { compressing = nil } } }
            }
        }
        .sheet(isPresented: Binding(get: { batchRenaming != nil }, set: { if !$0 { batchRenaming = nil; reload() } })) {
            NavigationStack {
                BatchRenameView(initial: batchRenaming ?? [], onDone: { reload() })
                    .navigationTitle("Rename")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { batchRenaming = nil } } }
            }
        }
        .navigationDestination(isPresented: $showStorage) { StorageStatsView(initialFolder: folder).navigationTitle("Storage") }
        .passwordPrompt(isPresented: $askPassword, wrong: wrongPassword) { pw in
            lastPassword = pw
            if let p = pendingExtract { Task { await extract(p.volumes, into: p.folder, password: pw) } }
        }
        .onAppear {
            reload()
            if isRoot { locations = Locations.all() }
        }
        .onChange(of: sortRaw) { reload() }
    }

    // MARK: Sections and rows

    @ViewBuilder private var placesSection: some View {
        Section("Places") {
            NavigationLink { RecentFilesView() } label: { Label("Recents", systemImage: "clock") }
            ForEach(locations) { loc in
                if let url = Locations.resolve(loc) {
                    NavigationLink { FilesBrowserView(folder: url) } label: { Label(loc.name, systemImage: url.path.contains("Mobile Documents") ? "icloud" : "folder") }
                        .contextMenu {
                            Button("Remove from Places", systemImage: "minus.circle", role: .destructive) {
                                Locations.remove(loc.id)
                                locations = Locations.all()
                            }
                        }
                } else {
                    Label("\(loc.name) (unavailable)", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        .swipeActions { Button("Remove", role: .destructive) { Locations.remove(loc.id); locations = Locations.all() } }
                }
            }
            Button { addingLocation = true } label: { Label("Add iCloud Drive or Files Folder", systemImage: "plus.circle") }
        }
    }

    @ViewBuilder private func row(_ item: FileItem) -> some View {
        if item.isFolder {
            NavigationLink { FilesBrowserView(folder: item.url) } label: { FileRow(item: item) }
                .contextMenu { menu(for: item) }
        } else if ArchiveFiles.isArchive(item.url) {
            NavigationLink { ArchiveBrowserView(volumes: ArchiveFiles.volumes(for: item.url)) } label: { FileRow(item: item) }
                .contextMenu { menu(for: item) }
        } else {
            Button { preview = item.url } label: { FileRow(item: item) }
                .foregroundStyle(.primary)
                .contextMenu { menu(for: item) }
                .draggable(item.url)
        }
    }

    @ViewBuilder private func menu(for item: FileItem) -> some View {
        if ArchiveFiles.isArchive(item.url) {
            Button("Extract Here", systemImage: "arrow.down.doc") {
                Task { await extract(ArchiveFiles.volumes(for: item.url), into: folder, password: nil) }
            }
            Button("Extract to NexUtility Output", systemImage: "tray.and.arrow.down") {
                Task { await extract(ArchiveFiles.volumes(for: item.url), into: NexPaths.defaultOutputFolder, password: nil) }
            }
            Button("Quick Look", systemImage: "eye") { preview = item.url }
        }
        Button("Compress", systemImage: "archivebox") { Task { await quickZip([item.url]) } }
        Button("Compress…", systemImage: "slider.horizontal.3") { compressing = [item.url] }
        if !item.isFolder { ShareLink(item: item.url) { Label("Share", systemImage: "square.and.arrow.up") } }
        Button("Rename", systemImage: "pencil") { renameText = item.name; renaming = item }
        Button("Duplicate", systemImage: "plus.square.on.square") {
            _ = try? FileManager.default.copyItem(at: item.url, to: NexPaths.uniqueURL(in: folder, fileName: item.name))
            reload()
        }
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = [item] }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if editMode == .active {
                Button("Done") { editMode = .inactive; selection = [] }
            } else {
                Menu {
                    Button("Select", systemImage: "checkmark.circle") { editMode = .active }
                    Button("Import Files", systemImage: "square.and.arrow.down") { importing = true }
                    Button("New Folder", systemImage: "folder.badge.plus") { newFolderName = ""; askingNewFolder = true }
                    Picker("Sort By", selection: $sortRaw) {
                        ForEach(FileSort.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Button("Storage Stats", systemImage: "chart.pie") { showStorage = true }
                    if isRoot {
                        Toggle("Auto-Extract Archives in Inbox", isOn: $autoExtract)
                    }
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
        }
        if editMode == .active {
            ToolbarItemGroup(placement: .bottomBar) {
                let urls = Array(selection)
                Button("Compress", systemImage: "archivebox") { Task { await quickZip(urls) } }.disabled(urls.isEmpty)
                Spacer()
                Button("Rename", systemImage: "pencil") { batchRenaming = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } }
                    .disabled(urls.isEmpty)
                Spacer()
                ShareLink(items: urls) { Label("Share", systemImage: "square.and.arrow.up") }.disabled(urls.isEmpty)
                Spacer()
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = items.filter { selection.contains($0.url) } }
                    .disabled(urls.isEmpty)
            }
        }
    }

    // MARK: Actions

    private func reload() {
        items = FileOps.list(folder, sort: sort)
        selection = selection.filter { u in items.contains { $0.url == u } }
    }

    private func copyIn(_ urls: [URL]) {
        var failed = 0
        for url in urls {
            SecurityScoped.access(url) {
                if (try? FileManager.default.copyItem(at: url, to: NexPaths.uniqueURL(in: folder, fileName: url.lastPathComponent))) == nil { failed += 1 }
            }
        }
        if failed > 0 { banner = "\(failed) item(s) couldn't be copied." }
        reload()
    }

    /// Zip with the Share-safe settings into this folder.
    private func quickZip(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        var options = CreateOperation.Options()
        CreatePreset.shareSafeZip.apply(to: &options)
        editMode = .inactive
        selection = []
        do {
            let r = try await JobRunner.shared.run(CreateOperation(sources: urls, folder: folder), options: options,
                                                   title: "Compress \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items")",
                                                   background: urls.count > 1) { r in
                JobSummary("Created \(r.files.first?.lastPathComponent ?? "archive")", outputs: r.files)
            }
            banner = "Created \(r.files.first?.lastPathComponent ?? "archive") (\(ByteFormat.string(Int64(clamping: r.outputBytes))))."
            Haptics.success()
        } catch is CancellationError {
        } catch {
            banner = error.localizedDescription
            Haptics.error()
        }
        reload()
    }

    private func extract(_ volumes: [URL], into target: URL, password: String?) async {
        var options = OptionsStore.load("extract", ExtractOperation.Options())
        options.deleteArchive = false
        pendingExtract = (volumes, target)
        do {
            let r = try await JobRunner.shared.run(ExtractOperation(archives: [volumes], password: password ?? lastPassword, folder: target),
                                                   options: options, title: "Extract \(volumes.first?.lastPathComponent ?? "archive")",
                                                   background: volumes.reduce(UInt64(0)) { $0 + CreateOperation.size(of: $1) } > 200_000_000) { r in
                JobSummary("Extracted \(r.fileCount) files", outputs: r.outputs)
            }
            pendingExtract = nil
            banner = "Extracted \(r.fileCount) file\(r.fileCount == 1 ? "" : "s")" + (target == folder ? "." : " to NexUtility Output.")
                + (r.problems.isEmpty ? "" : " \(r.problems.count) had problems.")
            Haptics.success()
        } catch let e as ArchiveError where e.isPasswordProblem {
            wrongPassword = e == .wrongPassword || password != nil
            askPassword = true
        } catch is CancellationError {
            pendingExtract = nil
        } catch {
            pendingExtract = nil
            banner = error.localizedDescription
            Haptics.error()
        }
        reload()
    }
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
