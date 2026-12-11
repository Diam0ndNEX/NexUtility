import SwiftUI
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers
import Photos
import NexCore
import NexUI

// Views shared by the video and audio tools.

/// A picked file and what the probe found.
struct MediaItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    var info: MediaInfo?
    var error: String?
}

/// The input list of a media tool: Files, Photos, drag and drop, reorder, info per file.
@MainActor
@Observable
final class MediaInputModel {
    var items: [MediaItem] = []
    var importing = false
    var urls: [URL] { items.filter { $0.error == nil }.map(\.url) }
    var first: MediaItem? { items.first }
    var totalDuration: Double { items.compactMap(\.info?.duration).reduce(0, +) }

    func add(_ new: [URL], replace: Bool = false) {
        if replace { items = [] }
        for url in new where !items.contains(where: { $0.url == url }) {
            let item = MediaItem(url: url)
            items.append(item)
            Task { await probe(item.id) }
        }
    }

    private func probe(_ id: UUID) async {
        guard let url = items.first(where: { $0.id == id })?.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let info = try await MediaProbe.probe(url)
            if let i = items.firstIndex(where: { $0.id == id }) { items[i].info = info }
        } catch {
            if let i = items.firstIndex(where: { $0.id == id }) { items[i].error = error.localizedDescription }
        }
    }

    func importFromPhotos(_ picks: [PhotosPickerItem]) async {
        importing = true
        defer { importing = false }
        var urls: [URL] = []
        for p in picks {
            if let movie = try? await p.loadTransferable(type: PickedMovie.self) { urls.append(movie.url) }
        }
        add(urls)
    }

    func remove(_ offsets: IndexSet) { items.remove(atOffsets: offsets) }
    func move(_ from: IndexSet, _ to: Int) { items.move(fromOffsets: from, toOffset: to) }
    func clear() { items = [] }
}

/// A video from the photo library, copied to a temporary file.
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NexMediaImports", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = NexPaths.uniqueURL(in: dir, fileName: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedMovie(url: dest)
        }
    }
}

enum MediaKind {
    case video, audio, any
    var types: [UTType] {
        let extra = MediaBridge.ffmpegOnly.compactMap { UTType(filenameExtension: $0) }
        switch self {
        case .video: return [.movie, .video, .mpeg4Movie, .quickTimeMovie] + extra
        case .audio: return [.audio, .movie, .video] + extra          // video files too: their sound
        case .any: return [.audiovisualContent] + extra
        }
    }
}

/// Files / Photos buttons and the list of picked files.
struct MediaInputSection: View {
    @Bindable var model: MediaInputModel
    var kind: MediaKind
    var multiple = true
    var reorderable = false
    var emptyHint: String
    @State private var photoPicks: [PhotosPickerItem] = []

    var body: some View {
        HStack(spacing: 12) {
            FilePickerButton(multiple ? "Files" : "Choose File", types: kind.types, multiple: multiple) { model.add($0, replace: !multiple) }
                .buttonStyle(.bordered)
            if kind != .audio {
                PhotosPicker(selection: $photoPicks, maxSelectionCount: multiple ? 50 : 1, matching: .videos,
                             preferredItemEncoding: .current) {
                    Label("Photos", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.bordered)
            }
            Spacer(minLength: 0)
            if model.importing { ProgressView() }
        }
        .onChange(of: photoPicks) {
            let picks = photoPicks
            guard !picks.isEmpty else { return }
            if !multiple { model.clear() }
            Task { await model.importFromPhotos(picks); photoPicks = [] }
        }
        if model.items.isEmpty {
            Text(emptyHint).font(.callout).foregroundStyle(.secondary)
        }
        ForEach(model.items) { item in MediaItemRow(item: item) }
            .onDelete { model.remove($0) }
            .onMove(perform: reorderable ? { model.move($0, $1) } : nil)
        if model.items.count > 1 {
            HStack {
                Text("\(model.items.count) files · \(MediaFormat.duration(model.totalDuration))").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clear", role: .destructive) { model.clear() }.font(.caption)
            }
        }
    }
}

struct MediaItemRow: View {
    let item: MediaItem
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.info?.hasVideo == false ? "waveform" : "film")
                .font(.title3).foregroundStyle(.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                if let e = item.error {
                    Text(e).font(.caption).foregroundStyle(.red)
                } else if let info = item.info {
                    Text(info.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text("Reading…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Progress of this tool's running job, with Cancel.
struct MediaJobStatus: View {
    let toolID: String
    @State private var runner = JobRunner.shared
    var body: some View {
        if let job = runner.activeJobs.first(where: { $0.toolID == toolID }) {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: job.progress.fraction ?? 0) {
                    HStack {
                        Text(job.progress.message.isEmpty ? "Working…" : job.progress.message).font(.caption).lineLimit(1)
                        Spacer()
                        Text("\(Int((job.progress.fraction ?? 0) * 100)) %").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Button("Cancel", role: .cancel) { job.cancel() }.font(.callout)
            }
        }
    }
}

/// Saved files, notes, failures, and Save to Photos for videos.
struct MediaResultView: View {
    let result: MediaBatchResult
    var isVideo = false
    @State private var savedToPhotos = false
    @State private var photosError: String?

    var body: some View {
        Label(result.summary, systemImage: result.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .foregroundStyle(result.failures.isEmpty ? Color.green : Color.orange)
        ForEach(result.notes, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
        ForEach(Array(result.failures.enumerated()), id: \.offset) { _, f in ErrorText("\(f.name): \(f.message)") }
        ForEach(result.outputs, id: \.self) { url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { MediaFormat.bytes(Int64($0)) } ?? ""
            Text("\(url.lastPathComponent) · \(size)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        ResultFilesView(result.outputs)
        if isVideo, !result.outputs.isEmpty {
            Button {
                Task { await saveToPhotos() }
            } label: {
                Label(savedToPhotos ? "Saved to Photos" : "Save to Photos", systemImage: savedToPhotos ? "checkmark" : "photo.badge.plus")
            }
            .disabled(savedToPhotos)
            if let photosError { ErrorText(photosError) }
        }
    }

    private func saveToPhotos() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            photosError = "NexUtility isn't allowed to add to Photos. Allow it in Settings › Apps › NexUtility › Photos."
            return
        }
        do {
            let urls = result.outputs
            try await PHPhotoLibrary.shared().performChanges {
                for u in urls { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: u) }
            }
            savedToPhotos = true
            Haptics.success()
        } catch {
            photosError = "Photos couldn't take this video: \(error.localizedDescription)"
        }
    }
}

/// Built-in and saved presets of a tool, plus "Save as Preset".
struct MediaPresetMenu<Options: Codable & Equatable, Builtin: Identifiable & Hashable>: View {
    let toolID: String
    @Binding var options: Options
    let builtins: [Builtin]
    let title: (Builtin) -> String
    let symbol: (Builtin) -> String
    let make: (Builtin) -> Options
    @State private var naming = false
    @State private var name = ""
    @State private var stores = LibraryStores.shared

    var body: some View {
        Menu {
            Section("Presets") {
                ForEach(builtins) { b in
                    Button { options = make(b); Haptics.tap() } label: { Label(title(b), systemImage: symbol(b)) }
                }
            }
            let saved = stores.presets(for: toolID)
            if !saved.isEmpty {
                Section("Saved") {
                    ForEach(saved) { p in
                        Button(p.name) {
                            if let o = LibraryStores.decodeOptions(Options.self, from: p.optionsJSON) { options = o; Haptics.tap() }
                        }
                    }
                }
                Section {
                    Menu("Delete Saved Preset") {
                        ForEach(saved) { p in Button(p.name, role: .destructive) { stores.presets.delete(id: p.id) } }
                    }
                }
            }
            Button { name = ""; naming = true } label: { Label("Save Current Settings…", systemImage: "square.and.arrow.down") }
        } label: {
            Label("Presets", systemImage: "slider.horizontal.3")
        }
        .alert("Save Preset", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") {
                let n = name.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { try? stores.savePreset(options, name: n, toolID: toolID) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// A labelled slider row with the value on the right.
struct MediaSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0
    let format: (Double) -> String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).monospacedDigit().foregroundStyle(.secondary)
            }
            if step > 0 {
                Slider(value: $value, in: range, step: step).accessibilityValue(format(value))
            } else {
                Slider(value: $value, in: range).accessibilityValue(format(value))
            }
        }
    }
}

/// Runs a media operation through the job runner (background-capable) and maps errors to text.
@MainActor
enum MediaRun {
    static func run<Op: ToolOperation>(_ op: Op, options: Op.Options, title: String) async -> (Op.Output?, String?)
    where Op.Output == MediaBatchResult {
        do {
            let r = try await JobRunner.shared.run(op, options: options, title: title, background: true) {
                JobSummary($0.summary, outputs: $0.outputs)
            }
            r.failures.isEmpty ? Haptics.success() : Haptics.error()
            return (r, nil)
        } catch is CancellationError {
            return (nil, nil)
        } catch {
            Haptics.error()
            return (nil, error.localizedDescription)
        }
    }

    static func title(for items: [MediaItem], verb: String) -> String {
        items.count == 1 ? "\(verb) \(items[0].url.lastPathComponent)" : "\(verb) \(items.count) files"
    }
}

/// A small heading between groups of options (Sections can't nest inside the options area).
struct OptionHeader: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.top, 8).accessibilityAddTraits(.isHeader)
    }
}
