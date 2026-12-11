import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import NexCore
import NexUI

/// Documents › PDF Workbench: one page grid for merging, reordering, rotating, deleting, duplicating and extracting.
public enum WorkbenchTool {
    public static let id = "documents.pdf-workbench"
    public static let info = ToolInfo(
        id: id,
        title: "PDF Workbench",
        subtitle: "See every page: drag to reorder, rotate, delete, duplicate, insert blanks, merge and extract",
        symbol: "square.grid.3x3.square",
        category: .documents,
        keywords: ["pdf", "pages", "organize", "reorder", "rearrange", "rotate", "delete pages", "remove pages", "duplicate",
                   "insert", "blank page", "merge", "extract", "thumbnails", "editor", "sort pages"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { WorkbenchView() } }
}

@MainActor
@Observable
final class WorkbenchModel {
    var files: [PDFSource] = []
    var pages: [WorkbenchPage] = []
    var selection: Set<UUID> = []
    private var undoStack: [[WorkbenchPage]] = []
    var canUndo: Bool { !undoStack.isEmpty }
    var message: String?

    private func snapshot() {
        undoStack.append(pages)
        if undoStack.count > 50 { undoStack.removeFirst() }
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        pages = last
        selection = selection.filter { id in pages.contains { $0.id == id } }
    }

    /// Adds PDFs (every page) and images at the end, or before `index`.
    func add(_ urls: [URL], at index: Int? = nil) {
        snapshot()
        var new: [WorkbenchPage] = []
        for url in urls {
            if ImageLoader.isImage(url) {
                new.append(WorkbenchPage(.image(url)))
                continue
            }
            let source = PDFSource(url: url)
            let fileIndex: Int
            if let existing = files.firstIndex(where: { $0.url == url }) { fileIndex = existing } else {
                files.append(source); fileIndex = files.count - 1
            }
            let count = PDFLoader.pageCount(url, password: files[fileIndex].password)
            if count == 0, PDFLoader.status(of: url) == .locked {
                message = "\(url.lastPathComponent) is protected. Open it in PDF Password first, or unlock it here."
                lockedPending = fileIndex
                continue
            }
            new += (0..<count).map { WorkbenchPage(.pdf(file: fileIndex, page: $0)) }
        }
        let at = min(index ?? pages.count, pages.count)
        pages.insert(contentsOf: new, at: at)
    }

    /// File waiting for a password.
    var lockedPending: Int?

    func unlock(password: String) -> Bool {
        guard let i = lockedPending, files.indices.contains(i), PDFLoader.check(files[i].url, password: password) else { return false }
        files[i].password = password
        lockedPending = nil
        message = nil
        add([files[i].url])
        return true
    }

    func insertBlank(after id: UUID?) {
        snapshot()
        var size = PaperSize.regionalDefault.size
        let ref = id.flatMap { id in pages.firstIndex { $0.id == id } } ?? (pages.isEmpty ? nil : pages.count - 1)
        if let ref, case .pdf(let f, let p) = pages[ref].content, let s = pageSize(file: f, page: p) { size = s }
        let page = WorkbenchPage(.blank(width: size.width, height: size.height))
        pages.insert(page, at: ref.map { $0 + 1 } ?? pages.count)
    }

    private func pageSize(file: Int, page: Int) -> CGSize? {
        guard files.indices.contains(file) else { return nil }
        let src = files[file]
        return SecurityScoped.access(src.url) {
            guard let doc = PDFDocument(url: src.url) else { return nil }
            if doc.isLocked, let pw = src.password { _ = doc.unlock(withPassword: pw) }
            return doc.page(at: page).map { PageGeometry.displaySize(of: $0) }
        }
    }

    func rotateSelected(by degrees: Int) {
        snapshot()
        for i in pages.indices where selection.contains(pages[i].id) {
            pages[i].rotation = PageGeometry.normalized(pages[i].rotation + degrees)
        }
    }

    func deleteSelected() {
        snapshot()
        pages.removeAll { selection.contains($0.id) }
        selection = []
    }

    func duplicateSelected() {
        snapshot()
        var out: [WorkbenchPage] = []
        for p in pages {
            out.append(p)
            if selection.contains(p.id) { out.append(WorkbenchPage(p.content, rotation: p.rotation)) }
        }
        pages = out
    }

    func moveSelected(toStart: Bool) {
        snapshot()
        let chosen = pages.filter { selection.contains($0.id) }
        let rest = pages.filter { !selection.contains($0.id) }
        pages = toStart ? chosen + rest : rest + chosen
    }

    func reverse() {
        snapshot()
        if selection.count > 1 {
            let idx = pages.indices.filter { selection.contains(pages[$0].id) }
            let reversed = idx.map { pages[$0] }.reversed()
            for (i, p) in zip(idx, reversed) { pages[i] = p }
        } else {
            pages.reverse()
        }
    }

    /// Drag and drop: moves the dragged pages (and the selection they belong to) before `target`.
    func move(_ ids: [UUID], before target: UUID) {
        let moving = Set(ids.count == 1 && selection.contains(ids[0]) ? Array(selection) : ids)
        guard !moving.contains(target) else { return }
        snapshot()
        let block = pages.filter { moving.contains($0.id) }
        pages.removeAll { moving.contains($0.id) }
        let at = pages.firstIndex { $0.id == target } ?? pages.count
        pages.insert(contentsOf: block, at: at)
    }

    func toggle(_ id: UUID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    func clear() {
        snapshot()
        pages = []; selection = []
    }

    var selectedPages: [WorkbenchPage] { pages.filter { selection.contains($0.id) } }
}

struct WorkbenchView: View {
    @State private var model = WorkbenchModel()
    @State private var addingFiles = false
    @State private var saving: [WorkbenchPage]?
    @State private var password = ""
    @State private var askingPassword = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        Group {
            if model.pages.isEmpty {
                ContentUnavailableView {
                    Label("No Pages Yet", systemImage: "square.grid.3x3.square")
                } description: {
                    Text("Add PDFs and images. Every page shows up here to reorder, rotate, delete or extract.")
                } actions: {
                    Button { addingFiles = true } label: { Label("Add PDFs or Images", systemImage: "plus") }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                grid
            }
        }
        .safeAreaInset(edge: .bottom) { if !model.pages.isEmpty { actionBar } }
        .navigationTitle(model.pages.isEmpty ? "PDF Workbench" : "\(model.pages.count.counted("page"))")
        .toolbar { toolbar }
        .fileImporter(isPresented: $addingFiles, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { add(urls) }
        }
        .acceptsFileDrops { add($0) }
        .sheet(isPresented: Binding(get: { saving != nil }, set: { if !$0 { saving = nil } })) {
            if let pages = saving {
                WorkbenchSaveSheet(files: model.files, pages: pages)
            }
        }
        .alert("Password Needed", isPresented: $askingPassword) {
            SecureField("Password", text: $password)
            Button("Unlock") {
                if !model.unlock(password: password) { Haptics.error() }
                password = ""
            }
            Button("Cancel", role: .cancel) { model.lockedPending = nil; password = "" }
        } message: {
            Text(model.message ?? "")
        }
        .task {
            if DemoMode.isActive, model.pages.isEmpty { model.add(SampleDocs.demoFiles()) }
        }
    }

    private func add(_ urls: [URL]) {
        model.add(urls)
        if model.lockedPending != nil { askingPassword = true }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: sizeClass == .regular ? 150 : 104), spacing: 14)]
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(Array(model.pages.enumerated()), id: \.element.id) { index, page in
                    WorkbenchCell(page: page, number: index + 1, files: model.files, selected: model.selection.contains(page.id))
                        .onTapGesture { model.toggle(page.id); Haptics.tap() }
                        .draggable(page.id.uuidString) {
                            WorkbenchCell(page: page, number: index + 1, files: model.files, selected: true).frame(width: 90)
                        }
                        .dropDestination(for: String.self) { ids, _ in
                            withAnimation(.snappy) { model.move(ids.compactMap(UUID.init(uuidString:)), before: page.id) }
                            return true
                        }
                        .contextMenu {
                            Button { model.selection = [page.id]; model.rotateSelected(by: 90) } label: { Label("Rotate Right", systemImage: "rotate.right") }
                            Button { model.selection = [page.id]; model.duplicateSelected() } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                            Button { model.insertBlank(after: page.id) } label: { Label("Insert Blank Page After", systemImage: "doc.badge.plus") }
                            Button { saving = [page] } label: { Label("Save This Page…", systemImage: "square.and.arrow.down") }
                            Button(role: .destructive) { model.selection = [page.id]; model.deleteSelected() } label: { Label("Delete", systemImage: "trash") }
                        }
                }
            }
            .padding()
            .animation(.snappy, value: model.pages)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if model.canUndo {
                Button { withAnimation { model.undo() } } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .keyboardShortcut("z", modifiers: .command)
            }
            Menu {
                Button { addingFiles = true } label: { Label("Add PDFs or Images", systemImage: "doc.badge.plus") }
                Button { model.insertBlank(after: model.selection.first) } label: { Label("Insert Blank Page", systemImage: "doc") }
                Divider()
                Button { model.selection = Set(model.pages.map(\.id)) } label: { Label("Select All", systemImage: "checkmark.circle") }
                Button { withAnimation { model.reverse() } } label: { Label(model.selection.count > 1 ? "Reverse Selected" : "Reverse Order", systemImage: "arrow.up.arrow.down") }
                Divider()
                Button(role: .destructive) { model.clear() } label: { Label("Remove All Pages", systemImage: "trash") }
            } label: {
                Label("More", systemImage: "plus.circle")
            }
            .disabled(false)
        }
    }

    private var actionBar: some View {
        HStack(spacing: 4) {
            if model.selection.isEmpty {
                Text("Tap pages to select, hold to drag").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button { saving = model.pages } label: { Label("Save PDF", systemImage: "square.and.arrow.down").fontWeight(.semibold) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
            } else {
                Button { model.selection = [] } label: { Text("\(model.selection.count) selected").font(.footnote.weight(.semibold)) }
                    .accessibilityHint("Clears the selection")
                Spacer()
                barButton("Rotate Left", "rotate.left") { model.rotateSelected(by: 270) }
                barButton("Rotate Right", "rotate.right") { model.rotateSelected(by: 90) }
                barButton("Duplicate", "plus.square.on.square") { model.duplicateSelected() }
                Menu {
                    Button { withAnimation { model.moveSelected(toStart: true) } } label: { Label("Move to Start", systemImage: "arrow.up.to.line") }
                    Button { withAnimation { model.moveSelected(toStart: false) } } label: { Label("Move to End", systemImage: "arrow.down.to.line") }
                    Button { saving = model.selectedPages } label: { Label("Save Selected Pages…", systemImage: "square.and.arrow.down") }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(minWidth: 40, minHeight: 40)
                }
                .accessibilityLabel("More Actions")
                barButton("Delete", "trash", role: .destructive) { withAnimation { model.deleteSelected() } }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func barButton(_ title: String, _ symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role) { action(); Haptics.tap() } label: {
            Image(systemName: symbol).font(.title3).frame(minWidth: 40, minHeight: 40)
        }
        .accessibilityLabel(title)
    }
}

struct WorkbenchCell: View {
    let page: WorkbenchPage
    let number: Int
    let files: [PDFSource]
    let selected: Bool

    var body: some View {
        VStack(spacing: 6) {
            thumbnail
                .aspectRatio(0.75, contentMode: .fit)
                .overlay(alignment: .topTrailing) {
<<<<<<< HEAD
                    // Selected: filled tint check. Not selected: a light ring on a soft shade, so it reads on
                    // white pages without a heavy black dot.
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(selected ? Color.white : Color.white.opacity(0.95), selected ? Color.accentColor : .clear)
                        .background(Circle().fill(selected ? Color.accentColor : Color.black.opacity(0.18)).padding(2))
                        .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
=======
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .background(Circle().fill(.background).padding(2))
>>>>>>> origin/main
                        .padding(6)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3)
                }
            Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(number), \(caption)")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    @ViewBuilder private var thumbnail: some View {
        switch page.content {
        case .pdf(let f, let p):
            if files.indices.contains(f) {
                DocsThumbnail(url: files[f].url, password: files[f].password, page: p, rotation: page.rotation)
            }
        case .image(let url):
            DocsThumbnail(url: url, rotation: page.rotation)
        case .blank:
            RoundedRectangle(cornerRadius: 4).fill(.white).shadow(radius: 1)
                .overlay(Text("Blank").font(.caption2).foregroundStyle(.gray))
                .rotationEffect(.degrees(Double(page.rotation)))
        }
    }

    private var caption: String {
        switch page.content {
        case .pdf(let f, let p):
            let name = files.indices.contains(f) ? files[f].baseName : "PDF"
            return "\(number) · \(name) p\(p + 1)"
        case .image(let url): return "\(number) · \(url.deletingPathExtension().lastPathComponent)"
        case .blank: return "\(number) · blank"
        }
    }
}

struct WorkbenchSaveSheet: View {
    let files: [PDFSource]
    let pages: [WorkbenchPage]
    @State private var options = WorkbenchOperation.Options()
    @State private var result: DocsResult?
    @State private var error: String?
    @State private var running = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Save As", selection: $options.asImages) {
                        Text("PDF").tag(false)
                        Text("Images").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if options.asImages {
                        Picker("Format", selection: $options.imageFormat) {
                            ForEach(DocImageFormat.allCases) { Text($0.title).tag($0) }
                        }
                        Picker("Resolution", selection: $options.dpi) {
                            ForEach([72.0, 150, 200, 300], id: \.self) { Text("\(Int($0)) DPI").tag($0) }
                        }
                    } else if files.count > 1 {
                        Toggle("Bookmark per Source File", isOn: $options.bookmarkPerFile)
                    }
                    DocsOutputSection(output: $options.output, allowReplace: files.count == 1 && !options.asImages)
                } footer: {
                    Text("\(pages.count.counted("page")) in this order.")
                }
                Section("Result") {
                    DocsResultSection(toolID: WorkbenchTool.id, result: result, error: error, emptyHint: "Tap Save.")
                }
            }
            .navigationTitle("Save")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(running ? "Saving…" : "Save") { Task { await save() } }
                        .disabled(running)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() async {
        running = true
        result = nil
        let op = WorkbenchOperation(files: files, pages: pages)
        (result, error) = await DocsRun.run(op, options: options, title: files.first?.url.lastPathComponent ?? "Pages",
                                            long: pages.count > 100)
        running = false
    }
}
