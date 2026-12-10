import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import NexCore
import NexUI

// MARK: Picking images

/// A file received from the Photos picker, copied into a private temp folder (keeps the original format).
struct PickedFile: Transferable {
    let url: URL

    static var importsFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("NexMediaImports", isDirectory: true)
    }

    static func store(_ received: URL) throws -> URL {
        let dir = importsFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(received.lastPathComponent)
        try FileManager.default.copyItem(at: received, to: dest)
        return dest
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { PickedFile(url: try store($0.file)) }
        FileRepresentation(importedContentType: .movie) { PickedFile(url: try store($0.file)) }
    }
}

/// What a picker row may offer.
public struct MediaPickKinds: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let images = MediaPickKinds(rawValue: 1)
    public static let videos = MediaPickKinds(rawValue: 2)
    public static let pdf = MediaPickKinds(rawValue: 4)
}

/// Photos · Files · Inbox · Paste, plus drag and drop on the surrounding view (use `.acceptsFileDrops`).
public struct ImagePickerBar: View {
    @Binding var urls: [URL]
    let multiple: Bool
    let kinds: MediaPickKinds
    var onChange: (() -> Void)?

    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showFiles = false
    @State private var showInbox = false
    @State private var loading = false
    @State private var message: String?

    public init(urls: Binding<[URL]>, multiple: Bool = true, kinds: MediaPickKinds = [.images, .pdf], onChange: (() -> Void)? = nil) {
        self._urls = urls; self.multiple = multiple; self.kinds = kinds; self.onChange = onChange
    }

    private var fileTypes: [UTType] {
        var t: [UTType] = []
        if kinds.contains(.images) { t += [.image] }
        if kinds.contains(.pdf) { t += [.pdf] }
        if kinds.contains(.videos) { t += [.movie] }
        return t
    }

    private var photoFilter: PHPickerFilter {
        if kinds.contains(.images) && kinds.contains(.videos) { return .any(of: [.images, .videos]) }
        return kinds.contains(.videos) ? .videos : .images
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PhotosPicker(selection: $photoItems, maxSelectionCount: multiple ? nil : 1, matching: photoFilter,
                             preferredItemEncoding: .current) {
                    pill("Photos", "photo.on.rectangle")
                }
                Button { showFiles = true } label: { pill("Files", "folder") }
                    .keyboardShortcut("o", modifiers: .command)
                Button { showInbox = true } label: { pill("Inbox", "tray") }
                if kinds.contains(.images) {
                    Button { paste() } label: { pill("Paste", "doc.on.clipboard") }
                }
            }
            .buttonStyle(.plain)
            if loading { ProgressView("Loading from Photos…").font(.caption) }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: fileTypes, allowsMultipleSelection: multiple) { result in
            if case .success(let picked) = result { add(picked) }
        }
        .sheet(isPresented: $showInbox) {
            InboxPicker(types: fileTypes, multiple: multiple) { add($0) }
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await loadPhotos(items) }
        }
    }

    private func pill(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.fill.tertiary, in: Capsule())
            .contentShape(Capsule())
    }

    private func add(_ new: [URL]) {
        guard !new.isEmpty else { return }
        if multiple { urls.append(contentsOf: new.filter { !urls.contains($0) }) } else { urls = [new[0]] }
        message = nil
        onChange?()
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        loading = true
        var loaded: [URL] = []
        var failed = 0
        for item in items {
            if let file = try? await item.loadTransferable(type: PickedFile.self) { loaded.append(file.url) } else { failed += 1 }
        }
        loading = false
        photoItems = []
        add(loaded)
        if failed > 0 { message = "\(failed) item\(failed == 1 ? "" : "s") could not be loaded (still in iCloud or unsupported)." }
    }

    private func paste() {
        #if canImport(UIKit)
        let images = UIPasteboard.general.images ?? []
        guard !images.isEmpty else { message = "The clipboard has no image."; return }
        var out: [URL] = []
        for (i, image) in images.enumerated() {
            guard let data = image.pngData() else { continue }
            let dir = PickedFile.importsFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(images.count == 1 ? "Pasted Image.png" : "Pasted Image \(i + 1).png")
            if (try? data.write(to: url)) != nil { out.append(url) }
        }
        add(out)
        #endif
    }
}

/// Lists Inbox files of the right type to pick from (things shared to NexUtility from other apps).
struct InboxPicker: View {
    let types: [UTType]
    let multiple: Bool
    let onPick: ([URL]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<URL>()
    @State private var items: [URL] = []

    var body: some View {
        NavigationStack {
            List(items, id: \.self, selection: $selection) { url in
                HStack(spacing: 12) {
                    ThumbnailView(url: url, size: 44)
                    VStack(alignment: .leading) {
                        Text(url.lastPathComponent).lineLimit(1)
                        Text(ByteFormat.string(MediaOutput.fileSize(url))).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if multiple {
                        if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
                    } else { onPick([url]); dismiss() }
                }
            }
            .environment(\.editMode, .constant(multiple ? .active : .inactive))
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView("Inbox is empty", systemImage: "tray",
                                           description: Text("Share photos or files to NexUtility from any app and they appear here."))
                }
            }
            .navigationTitle("Inbox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if multiple {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add \(selection.count)") { onPick(items.filter { selection.contains($0) }); dismiss() }
                            .disabled(selection.isEmpty)
                    }
                }
            }
        }
        .onAppear {
            items = Inbox.items().filter { url in
                guard let t = UTType(filenameExtension: url.pathExtension) else { return false }
                return types.contains { t.conforms(to: $0) }
            }
        }
    }
}

// MARK: Thumbnails

/// Loads a small upright preview off the main thread.
public struct ThumbnailView: View {
    let url: URL
    var size: CGFloat = 64
    @State private var image: UIImage?

    public init(url: URL, size: CGFloat = 64) { self.url = url; self.size = size }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.fill.tertiary)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: url.pathExtension.lowercased() == "pdf" ? "doc.richtext" : "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: url) { image = await Self.load(url, pixels: Int(size * 3)) }
        .accessibilityLabel(url.lastPathComponent)
    }

    static func load(_ url: URL, pixels: Int) async -> UIImage? {
        await Task.detached(priority: .utility) {
            if let item = ImageItem.expand([url]).first, let cg = try? item.load(maxPixel: pixels) { return UIImage(cgImage: cg) }
            return await VideoThumbnail.image(url, maxPixel: pixels)
        }.value
    }
}

/// A row of picked files with remove buttons and a count.
public struct ImageStrip: View {
    @Binding var urls: [URL]
    var onChange: (() -> Void)?
    public init(urls: Binding<[URL]>, onChange: (() -> Void)? = nil) { self._urls = urls; self.onChange = onChange }

    public var body: some View {
        if !urls.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(urls, id: \.self) { url in
                            ThumbnailView(url: url, size: 72)
                                .overlay(alignment: .topTrailing) {
                                    Button {
                                        urls.removeAll { $0 == url }
                                        onChange?()
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.6))
                                            .font(.title3)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(2)
                                    .accessibilityLabel("Remove \(url.lastPathComponent)")
                                }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(height: 78)
                HStack {
                    Text("\(urls.count) file\(urls.count == 1 ? "" : "s") · \(ByteFormat.string(urls.reduce(0) { $0 + MediaOutput.fileSize($1) }))")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear", role: .destructive) { urls = []; onChange?() }.font(.caption).buttonStyle(.borderless)
                }
            }
        }
    }
}

// MARK: Results

/// Converted files with size change, share and Save to Photos.
public struct ImageResultsView: View {
    let results: [ImageResult]
    @State private var saveMessage: String?
    @State private var saving = false
    public init(_ results: [ImageResult]) { self.results = results }

    public var body: some View {
        if !results.isEmpty {
            let inTotal = results.reduce(Int64(0)) { $0 + $1.inputBytes }
            let outTotal = results.reduce(Int64(0)) { $0 + $1.outputBytes }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(results.count) file\(results.count == 1 ? "" : "s") saved to \(NexPaths.displayPath(results[0].output.deletingLastPathComponent()))")
                    .font(.subheadline.weight(.semibold))
                if inTotal > 0 {
                    Text("\(ByteFormat.string(inTotal)) → \(ByteFormat.string(outTotal)) (\(Self.percent(1 - Double(outTotal) / Double(inTotal))))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            ForEach(results) { r in
                HStack(spacing: 12) {
                    ThumbnailView(url: r.output, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.output.lastPathComponent).lineLimit(1)
                        Text("\(r.width) × \(r.height) · \(ByteFormat.string(r.outputBytes))"
                             + (r.inputBytes > 0 ? " · \(Self.percent(r.savedFraction))" : ""))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        if let note = r.note { Text(note).font(.caption).foregroundStyle(.orange) }
                    }
                    Spacer()
                    ShareLink(item: r.output) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                }
            }
            HStack {
                if results.count > 1 {
                    ShareLink(items: results.map(\.output)) { Label("Share All", systemImage: "square.and.arrow.up.on.square") }
                }
                Spacer()
                Button {
                    saving = true
                    Task {
                        do {
                            try await PhotoLibrarySaver.save(results.map(\.output))
                            saveMessage = "Saved to Photos"
                            Haptics.success()
                        } catch { saveMessage = error.localizedDescription }
                        saving = false
                    }
                } label: { Label(saving ? "Saving…" : "Save to Photos", systemImage: "photo.badge.arrow.down") }
                    .disabled(saving)
            }
            .buttonStyle(.borderless)
            if let saveMessage { Text(saveMessage).font(.caption).foregroundStyle(.secondary) }
        }
    }

    /// "−42%" when smaller, "+10%" when bigger.
    static func percent(_ saved: Double) -> String {
        let p = Int((saved * 100).rounded())
        return p >= 0 ? "−\(p)%" : "+\(-p)%"
    }
}

/// Progress and cancel for the running job of a tool.
public struct ToolJobProgress: View {
    let toolID: String
    @State private var runner = JobRunner.shared
    public init(toolID: String) { self.toolID = toolID }
    public var body: some View {
        if let job = runner.activeJobs.first(where: { $0.toolID == toolID }) {
            VStack(alignment: .leading) {
                ProgressView(value: job.progress.fraction ?? 0) { Text(job.progress.message).font(.caption).lineLimit(1) }
                Button("Cancel", role: .cancel) { job.cancel() }.buttonStyle(.borderless)
            }
        }
    }
}

// MARK: Before / after

/// Drag the divider to compare two images of the same aspect ratio. Pinch to zoom.
public struct CompareSlider: View {
    let before: UIImage
    let after: UIImage
    @State private var split: CGFloat = 0.5
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    public init(before: UIImage, after: UIImage) { self.before = before; self.after = after }

    public var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Image(uiImage: after).resizable().scaledToFit()
                Image(uiImage: before).resizable().scaledToFit()
                    .mask(alignment: .leading) { Rectangle().frame(width: max(0, w * split)) }
                Rectangle().fill(.white).frame(width: 2).shadow(radius: 2)
                    .offset(x: w * split - 1)
                Circle().fill(.white).frame(width: 30, height: 30)
                    .overlay { Image(systemName: "arrow.left.and.right").font(.caption.bold()).foregroundStyle(.black) }
                    .shadow(radius: 3)
                    .offset(x: w * split - 15)
            }
            .frame(width: w, height: geo.size.height)
            .scaleEffect(zoom * pinch)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in split = min(max(v.location.x / w, 0), 1) })
            .simultaneousGesture(MagnifyGesture().updating($pinch) { v, s, _ in s = v.magnification }
                .onEnded { v in zoom = min(max(zoom * v.magnification, 1), 8) })
            .onTapGesture(count: 2) { withAnimation { zoom = zoom > 1 ? 1 : 3 } }
            .overlay(alignment: .top) {
                HStack {
                    Text("Before").padding(4).background(.ultraThinMaterial, in: Capsule())
                    Spacer()
                    Text("After").padding(4).background(.ultraThinMaterial, in: Capsule())
                }
                .font(.caption2.weight(.semibold)).padding(6)
            }
            .clipped()
        }
        .aspectRatio(after.size.width / max(after.size.height, 1), contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Before and after comparison")
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: split = min(split + 0.1, 1)
            case .decrement: split = max(split - 0.1, 0)
            @unknown default: break
            }
        }
    }
}

// MARK: Colour field

/// A colour picker stored as "#RRGGBB".
public struct HexColorPicker: View {
    let title: String
    @Binding var hex: String
    public init(_ title: String, hex: Binding<String>) { self.title = title; self._hex = hex }
    public var body: some View {
        ColorPicker(title, selection: Binding(
            get: { Color(hex: hex) },
            set: { c in
                let ui = UIColor(c)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                hex = RGB(r: Double(r), g: Double(g), b: Double(b)).hex
            }), supportsOpacity: false)
    }
}

/// A labelled slider with its value on the right.
public struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var format: (Double) -> String = { String(Int($0.rounded())) }
    public init(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double = 1,
                format: @escaping (Double) -> String = { String(Int($0.rounded())) }) {
        self.title = title; self._value = value; self.range = range; self.step = step; self.format = format
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step) { Text(title) }
        }
    }
}
