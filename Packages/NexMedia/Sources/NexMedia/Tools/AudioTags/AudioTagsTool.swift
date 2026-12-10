import SwiftUI
import PhotosUI
import NexCore
import NexUI
import UIKit

/// Writes tags into a copy of the file (the sound is copied, not re-encoded).
public struct AudioTagsOperation: ToolOperation {
    public let input: URL
    public var artwork: Data?
    public var toolID: String { AudioTagsTool.id }
    public init(input: URL, artwork: Data?) { self.input = input; self.artwork = artwork }

    public func run(options: AudioTags, context: JobContext) async throws -> MediaBatchResult {
        let scoped = input.startAccessingSecurityScopedResource()
        defer { if scoped { input.stopAccessingSecurityScopedResource() } }
        var tags = options
        tags.artwork = artwork
        let tagged = try await AudioTagIO.write(tags, to: input, workspace: context.workspace) { context.report($0, "Writing tags") }
        let url = try context.commit(tagged, to: MediaFiles.folder("Audio"), name: input.lastPathComponent)
        var r = MediaBatchResult()
        r.outputs = [url]
        r.notes = ["Saved as a copy with the new tags; the sound wasn't re-encoded."]
        return r
    }
}

/// Media › Audio Tags: title, artist, album, track, year, genre, comment and cover art.
public enum AudioTagsTool {
    public static let id = "media.audio-tags"
    public static let info = ToolInfo(
        id: id, title: "Audio Tags",
        subtitle: "Edit title, artist, album, track and cover art of M4A, MP3 and FLAC",
        symbol: "music.note.list", category: .media,
        keywords: ["tags", "id3", "metadata", "mp3", "m4a", "flac", "artist", "album", "cover", "artwork", "title", "track", "genre", "year", "music"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { AudioTagsView() } }
}

struct AudioTagsView: View {
    @State private var input = MediaInputModel()
    @State private var tags = AudioTags()
    @State private var loadedFor: URL?
    @State private var artPick: PhotosPickerItem?
    @State private var result: MediaBatchResult?
    @State private var error: String?

    private var supported: Bool {
        guard let ext = input.first?.url.pathExtension.lowercased() else { return false }
        return ["m4a", "m4r", "m4b", "mp4", "m4v", "mov", "aac", "flac", "mp3"].contains(ext)
    }

    var body: some View {
        ToolScreen(runTitle: "Save Tags", canRun: supported && input.first?.error == nil, run: { await run() }) {
            MediaInputSection(model: input, kind: .audio, multiple: false, emptyHint: "Pick an M4A, MP3 or FLAC file.")
            if input.first != nil, !supported {
                ErrorText("Tags can be written to M4A, M4R, MP4, FLAC and MP3 files.")
            }
        } options: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.15))
                    if let d = tags.artwork, let img = UIImage(data: d) {
                        Image(uiImage: img).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "music.note").font(.largeTitle).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 86, height: 86).clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel(tags.artwork == nil ? "No cover" : "Cover image")
                VStack(alignment: .leading, spacing: 8) {
                    PhotosPicker(selection: $artPick, matching: .images) { Label("Choose Cover", systemImage: "photo") }
                    if tags.artwork != nil { Button("Remove Cover", role: .destructive) { tags.artwork = nil } }
                }
                .buttonStyle(.borderless)
            }
            AudioTagFields(tags: $tags)
            TextField("Album artist", text: $tags.albumArtist)
            TextField("Genre", text: $tags.genre)
            HStack {
                TextField("Year", text: $tags.year).keyboardType(.numberPad)
                TextField("Track", text: $tags.track).keyboardType(.numbersAndPunctuation)
            }
            TextField("Comment", text: $tags.comment, axis: .vertical).lineLimit(1...4)
        } result: {
            if let error { ErrorText(error) }
            MediaJobStatus(toolID: AudioTagsTool.id)
            if let result { MediaResultView(result: result) }
            if result == nil, error == nil, input.first == nil {
                Text("The edited file is saved as a copy in NexUtility Output › Audio.").foregroundStyle(.secondary)
            }
        }
        .acceptsFileDrops { input.add(Array($0.prefix(1)), replace: true) }
        .task(id: input.first?.url) { await loadTags() }
        .onChange(of: artPick) {
            guard let artPick else { return }
            Task {
                if let data = try? await artPick.loadTransferable(type: Data.self) { tags.artwork = Self.coverData(data) }
                self.artPick = nil
            }
        }
        .task { if DemoMode.isActive, input.items.isEmpty, let u = await Task.detached(operation: { SampleMedia.demoAudio() }).value { input.add([u]) } }
    }

    private func loadTags() async {
        guard let url = input.first?.url, url != loadedFor else { return }
        loadedFor = url
        result = nil; error = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        tags = await AudioTagIO.read(url)
        if tags.title.isEmpty { tags.title = url.deletingPathExtension().lastPathComponent }
    }

    /// Cover art as a JPEG at most 1400 px (keeps files small; what music apps expect).
    static func coverData(_ data: Data) -> Data? {
        guard let img = UIImage(data: data) else { return nil }
        let side = max(img.size.width, img.size.height)
        guard side > 1400 else { return img.jpegData(compressionQuality: 0.9) }
        let scale = 1400 / side
        let size = CGSize(width: (img.size.width * scale).rounded(), height: (img.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private func run() async {
        guard let url = input.first?.url else { return }
        error = nil; result = nil
        let op = AudioTagsOperation(input: url, artwork: tags.artwork)
        let (r, e) = await MediaRun.run(op, options: tags, title: "Tags of \(url.lastPathComponent)")
        result = r; error = e
    }
}
