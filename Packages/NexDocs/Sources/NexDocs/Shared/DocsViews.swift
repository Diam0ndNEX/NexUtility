import SwiftUI
import PDFKit
import QuickLook
import UniformTypeIdentifiers
import NexCore
import NexUI

// MARK: - Input list

/// The input list every PDF tool shares: add files or a whole folder, see page counts, unlock protected files,
/// reorder and remove.
struct DocsFileList: View {
    @Binding var sources: [PDFSource]
    var allowPDFs = true
    var allowImages = false
    var single = false
    var addTitle = "Add PDFs"

    @State private var pending: [URL] = []
    @State private var passwordText = ""
    @State private var passwordWrong = false
    @State private var showingPassword = false
    @State private var showingImporter = false
    @State private var pickingFolder = false

    private var types: [UTType] {
        var t: [UTType] = []
        if allowPDFs { t.append(.pdf) }
        if allowImages { t.append(.image) }
        return t
    }

    var body: some View {
        ForEach(sources) { source in
            DocsFileRow(source: source) {
                pending = [source.url]; askPassword()
            }
        }
        .onMove { sources.move(fromOffsets: $0, toOffset: $1) }
        .onDelete { sources.remove(atOffsets: $0) }

        HStack(spacing: 16) {
            // One importer for both buttons: two .fileImporter modifiers side by side can leave
            // the picker's Open button doing nothing.
            Button { pickingFolder = false; showingImporter = true } label: {
                Label(sources.isEmpty || single ? addTitle : "Add More", systemImage: "folder")
            }
            .keyboardShortcut("o", modifiers: .command)
            if !single {
                Button { pickingFolder = true; showingImporter = true } label: { Label("Add Folder", systemImage: "folder.badge.plus") }
            }
            Spacer()
            if sources.count > 1 {
                Button(role: .destructive) { sources = [] } label: { Text("Clear") }
            }
        }
        .buttonStyle(.borderless)
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: pickingFolder ? [.folder] : types,
                      allowsMultipleSelection: !pickingFolder && !single) { result in
            guard case .success(let urls) = result else { return }
            if pickingFolder, let folder = urls.first {
                add(DocsFolder.files(in: folder, pdfs: allowPDFs, images: allowImages))
            } else {
                add(urls)
            }
        }
        .alert("Password Needed", isPresented: $showingPassword) {
            SecureField("Password", text: $passwordText)
            Button("Unlock") { unlock() }
            Button("Skip", role: .cancel) { nextPassword(skipCurrent: true) }
        } message: {
            Text(passwordWrong ? "That password didn't work. Try again." : "\(pending.first?.lastPathComponent ?? "This PDF") is protected.")
        }
    }

    private func add(_ urls: [URL]) {
        let fresh = urls.filter { url in !sources.contains { $0.url == url } }
        let list = single ? Array(fresh.prefix(1)) : fresh
        if single { sources = [] }
        for url in list {
            sources.append(PDFSource(url: url))
            if !ImageLoader.isImage(url), PDFLoader.status(of: url) == .locked { pending.append(url) }
        }
        if !pending.isEmpty { askPassword() }
    }

    private func askPassword() {
        passwordText = ""
        passwordWrong = false
        showingPassword = true
    }

    private func unlock() {
        guard let url = pending.first else { return }
        if PDFLoader.check(url, password: passwordText) {
            if let i = sources.firstIndex(where: { $0.url == url }) { sources[i].password = passwordText }
            nextPassword(skipCurrent: false)
        } else {
            passwordWrong = true
            passwordText = ""
            Haptics.error()
            Task { @MainActor in showingPassword = true }
        }
    }

    private func nextPassword(skipCurrent: Bool) {
        if !pending.isEmpty { pending.removeFirst() }
        if !pending.isEmpty { Task { @MainActor in askPassword() } }
    }
}

struct DocsFileRow: View {
    let source: PDFSource
    let unlock: () -> Void
    @State private var status: PDFStatus?
    @State private var pages = 0

    private var isImage: Bool { ImageLoader.isImage(source.url) }

    var body: some View {
        HStack(spacing: 12) {
            DocsThumbnail(url: source.url, password: source.password)
                .frame(width: 36, height: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Group {
                    if isImage {
                        Text("Image")
                    } else {
                        switch status {
                        case .ok(let n): Text(n.counted("page"))
                        case .locked:
                            if source.password != nil { Text("\(pages.counted("page")) · unlocked") } else { Text("Protected").foregroundStyle(.orange) }
                        case .damaged: Text("Can't be read").foregroundStyle(.red)
                        case nil: Text(" ")
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if status == .locked, source.password == nil {
                Button(action: unlock) { Image(systemName: "lock.fill").foregroundStyle(.orange) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Unlock \(source.url.lastPathComponent)")
            }
        }
        .accessibilityElement(children: .combine)
        .task(id: source.password ?? "") {
            guard !isImage else { return }
            let url = source.url, password = source.password
            let (s, n) = await Task.detached(priority: .utility) { () -> (PDFStatus, Int) in
                let s = PDFLoader.status(of: url)
                return (s, PDFLoader.pageCount(url, password: password))
            }.value
            status = s
            pages = n
        }
    }
}

/// Lists the PDFs (and images) directly inside a picked folder, sorted by name. Keeps access to the folder
/// open for this launch so its files can be read later.
enum DocsFolder {
    nonisolated(unsafe) private static var open: Set<URL> = []

    static func files(in folder: URL, pdfs: Bool, images: Bool) -> [URL] {
        if !open.contains(folder), folder.startAccessingSecurityScopedResource() { open.insert(folder) }
        let fm = FileManager.default
        let raw = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.ubiquitousItemDownloadingStatusKey],
                                               options: [])) ?? []
        // iCloud Drive files that aren't on the device yet: older systems list them as hidden
        // ".Name.pdf.icloud" placeholders. Map them to their real names and ask iCloud to fetch them;
        // opening goes through a coordinated read, which waits for the download.
        let items: [URL] = raw.compactMap { url in
            var name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
                let real = folder.appendingPathComponent(name)
                try? fm.startDownloadingUbiquitousItem(at: real)
                return real
            }
            if name.hasPrefix(".") { return nil }
            if let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
               status == .notDownloaded {
                try? fm.startDownloadingUbiquitousItem(at: url)
            }
            return url
        }
        return items.filter { url in
            (pdfs && url.pathExtension.lowercased() == "pdf") || (images && ImageLoader.isImage(url))
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

// MARK: - Thumbnails

/// First-page (or any page) thumbnail of a PDF, or a small preview of an image. Rendered off the main thread.
struct DocsThumbnail: View {
    let url: URL
    var password: String?
    var page = 0
    var rotation = 0
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(.fill.tertiary)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .rotationEffect(.degrees(Double(rotation)))
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
            } else {
                Image(systemName: ImageLoader.isImage(url) ? "photo" : "doc.richtext").foregroundStyle(.secondary)
            }
        }
        .task(id: "\(url.path)#\(page)#\(password ?? "")") {
            image = await ThumbnailCache.shared.thumbnail(url: url, password: password, page: page)
        }
        .accessibilityHidden(true)
    }
}

actor ThumbnailCache {
    static let shared = ThumbnailCache()
    private var cache: [String: CGImage] = [:]
    private var order: [String] = []

    func thumbnail(url: URL, password: String?, page: Int, maxPixel: Int = 220) -> CGImage? {
        let key = "\(url.path)#\(page)#\(maxPixel)"
        if let hit = cache[key] { return hit }
        let image: CGImage? = SecurityScoped.access(url) {
            if ImageLoader.isImage(url) { return ImageLoader.load(url, maxPixel: maxPixel) }
            guard let doc = PDFDocument(url: url) else { return nil }
            if doc.isLocked { guard let password, doc.unlock(withPassword: password) else { return nil } }
            guard let p = doc.page(at: page) else { return nil }
            let size = PageGeometry.displaySize(of: p)
            let dpi = Double(maxPixel) / Double(max(size.width, size.height)) * 72
            return PageRenderer.image(of: p, dpi: dpi)
        }
        if let image {
            cache[key] = image
            order.append(key)
            if order.count > 400 { cache.removeValue(forKey: order.removeFirst()) }
        }
        return image
    }
}

// MARK: - Output and results

/// Where results go: new file (name template) or replace the original.
struct DocsOutputSection: View {
    @Binding var output: OutputOptions
    var allowReplace = true
    var tokens = "{name} {n} {date}"
    @State private var confirming = false
    @AppStorage(SettingsKey.confirmDestructive) private var confirmDestructive = true

    var body: some View {
        if allowReplace {
            Picker("Save As", selection: $output.destination) {
                ForEach(OutputOptions.Destination.allCases) { Text($0.title).tag($0) }
            }
            .onChange(of: output.destination) { _, new in
                if new == .replaceOriginal, confirmDestructive { confirming = true }
            }
            .confirmationDialog("Replace the original files?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Replace Originals", role: .destructive) {}
                Button("Save New Files", role: .cancel) { output.destination = .outputFolder }
            } message: {
                Text("The changed PDFs are written over the files you picked. This can't be undone.")
            }
        }
        if output.destination == .outputFolder || !allowReplace {
            VStack(alignment: .leading, spacing: 4) {
                TextField("File Name", text: $output.nameTemplate)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Text("Use \(tokens). Saved to \(DocsOutput.folder.lastPathComponent).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Label("The original file is overwritten.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        }
    }
}

/// Progress, errors and the files a document job made, with preview and share.
struct DocsResultSection: View {
    let toolID: String
    let result: DocsResult?
    let error: String?
    var emptyHint = "Add files, then run."
    @State private var preview: URL?
    @State private var runner = JobRunner.shared

    var body: some View {
        if let job = runner.activeJobs.first(where: { $0.toolID == toolID }) {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: job.progress.fraction ?? 0) {
                    Text(job.progress.message.isEmpty ? "Working…" : job.progress.message).font(.caption).lineLimit(1)
                }
                Button("Cancel", role: .cancel) { job.cancel() }.buttonStyle(.borderless)
            }
        }
        if let error { ErrorText(error) }
        if let result {
            Label(result.summary, systemImage: result.files.isEmpty ? "info.circle" : "checkmark.circle.fill")
                .foregroundStyle(result.files.isEmpty ? Color.secondary : Color.green)
                .font(.subheadline.weight(.semibold))
                .quickLookPreview($preview, in: result.files.map(\.url))
            ForEach(result.details, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            ForEach(result.files) { file in
                Button { preview = file.url } label: { DocsResultRow(file: file) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { preview = file.url } label: { Label("Preview", systemImage: "eye") }
                        ShareLink(item: file.url) { Label("Share", systemImage: "square.and.arrow.up") }
                    }
            }
            if result.files.count > 1 {
                ShareLink(items: result.files.map(\.url)) { Label("Share All", systemImage: "square.and.arrow.up.on.square") }
            }
            if let text = result.text, !text.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Text").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        CopyButton(text).buttonStyle(.borderless)
                    }
                    Text(text.count > 3000 ? String(text.prefix(3000)) + "…" : text)
                        .font(.callout)
                        .textSelection(.enabled)
                        .lineLimit(12)
                }
            }
        } else if error == nil, runner.activeJobs.first(where: { $0.toolID == toolID }) == nil {
            Text(emptyHint).foregroundStyle(.secondary)
        }
    }
}

struct DocsResultRow: View {
    let file: DocsResultFile
    var body: some View {
        HStack(spacing: 12) {
            DocsThumbnail(url: file.url).frame(width: 36, height: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text([file.pages.map { $0.counted("page") }, ByteFormat.string(file.bytes)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                if let note = file.note { Text(note).font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            ShareLink(item: file.url) { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Share \(file.url.lastPathComponent)")
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Presets

/// Presets menu for a tool: built-in presets, the user's own, save and delete.
struct DocsPresetsMenu<O: Codable & Equatable>: View {
    let toolID: String
    @Binding var options: O
    var builtIn: [(String, O)] = []
    @State private var naming = false
    @State private var name = ""
    @State private var library = LibraryStores.shared

    var body: some View {
        Menu {
            if !builtIn.isEmpty {
                Section("Presets") {
                    ForEach(builtIn.indices, id: \.self) { i in
                        Button(builtIn[i].0) { options = builtIn[i].1; Haptics.tap() }
                    }
                }
            }
            let mine = library.presets(for: toolID)
            if !mine.isEmpty {
                Section("My Presets") {
                    ForEach(mine, id: \.id) { p in
                        Button(p.name) {
                            if let o = LibraryStores.decodeOptions(O.self, from: p.optionsJSON) { options = o; Haptics.tap() }
                        }
                    }
                }
                Menu("Delete Preset") {
                    ForEach(mine, id: \.id) { p in Button(p.name, role: .destructive) { library.presets.delete(id: p.id) } }
                }
            }
            Button { name = ""; naming = true } label: { Label("Save Current Settings…", systemImage: "plus") }
        } label: {
            Label("Presets", systemImage: "slider.horizontal.below.square.and.square.filled")
        }
        .alert("Save Preset", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") {
                let n = name.trimmingCharacters(in: .whitespaces)
                guard !n.isEmpty else { return }
                try? library.savePreset(options, name: n, toolID: toolID)
                Haptics.success()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - Running

@MainActor
enum DocsRun {
    /// Runs a document job through the shared runner (progress banner, cancel, History).
    static func run<Op: ToolOperation>(_ op: Op, options: Op.Options, title: String, long: Bool = false) async
        -> (DocsResult?, String?) where Op.Output == DocsResult {
        do {
            let r = try await JobRunner.shared.run(op, options: options, title: title, background: long) { $0.jobSummary }
            Haptics.success()
            return (r, nil)
        } catch is CancellationError {
            return (nil, nil)
        } catch {
            Haptics.error()
            return (nil, error.localizedDescription)
        }
    }

    /// "file.pdf" or "3 files" for History titles.
    static func title(_ sources: [PDFSource]) -> String {
        sources.count == 1 ? sources[0].url.lastPathComponent : "\(sources.count) files"
    }

    /// Sample PDFs for the UI tour.
    static func demoSources(_ index: Int? = nil) -> [PDFSource] {
        guard DemoMode.isActive else { return [] }
        let files = SampleDocs.demoFiles().map { PDFSource(url: $0) }
        if let index, files.indices.contains(index) { return [files[index]] }
        return files
    }
}
