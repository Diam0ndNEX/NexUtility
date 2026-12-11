import SwiftUI
import NexCore
import NexUI

/// Media › Image Stitch.
public enum ImageStitchTool {
    public static let id = "media.image-stitch"
    public static let info = ToolInfo(
        id: id,
        title: "Image Stitch",
        subtitle: "Join images vertically, side by side or in a grid; merges scrolling screenshots",
        symbol: "rectangle.split.1x2",
        category: .media,
        keywords: ["stitch", "combine", "merge", "join", "collage", "grid", "long screenshot", "scrolling screenshot",
                   "panorama", "side by side", "vertical", "horizontal"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ImageStitchView() } }
}

struct ImageStitchView: View {
    @State private var urls: [URL] = []
    @State private var options = ImageStitchOperation.Options()
    @State private var preview: UIImage?
    @State private var previewNote: String?
    @State private var result: ImageResult?
    @State private var error: String?
    @State private var runner = JobRunner.shared

    var body: some View {
        ToolScreen(runTitle: "Stitch", canRun: urls.count >= 2, run: { await run() }) {
            ImagePickerBar(urls: $urls) { result = nil }
            if urls.isEmpty {
                Text("Pick two or more images. For a long screenshot, pick the screenshots from top to bottom.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(urls, id: \.self) { url in
                HStack(spacing: 12) {
                    ThumbnailView(url: url, size: 44)
                    Text(url.lastPathComponent).lineLimit(1)
                    Spacer()
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                }
            }
            .onMove { urls.move(fromOffsets: $0, toOffset: $1); result = nil }
            .onDelete { urls.remove(atOffsets: $0); result = nil }
            if urls.count > 1 { Text("Drag to reorder, swipe to remove.").font(.caption).foregroundStyle(.secondary) }
        } options: {
            Picker("Layout", selection: $options.layout) {
                ForEach(ImageStitchOperation.Layout.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if options.layout == .vertical {
                Toggle("Merge scrolling screenshots", isOn: $options.removeOverlap)
            }
            if options.layout == .grid {
                Stepper("Columns: \(options.columns)", value: $options.columns, in: 1...8)
                Toggle("Fill cells (crop)", isOn: $options.fillCells)
            } else {
                Toggle(options.layout == .vertical ? "Same width" : "Same height", isOn: $options.matchSize)
            }
            Stepper("Spacing: \(options.spacing) px", value: $options.spacing, in: 0...200, step: 4)
            Stepper("Border: \(options.padding) px", value: $options.padding, in: 0...200, step: 4)
            Stepper("Corner radius: \(options.cornerRadius) px", value: $options.cornerRadius, in: 0...200, step: 4)
            HexColorPicker("Background", hex: $options.background)
            Picker("Format", selection: $options.format) {
                ForEach(ImageFormat.writable.filter { $0 != .gif && $0 != .bmp }) { Text($0.title).tag($0) }
            }
            if options.format.isLossy {
                ValueSlider("Quality", value: $options.quality, in: 0.3...1, step: 0.01) { "\(Int(($0 * 100).rounded()))" }
            }
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: ImageStitchTool.id)
            if let preview {
                Image(uiImage: preview)
                    .resizable().scaledToFit()
                    .frame(maxHeight: 520)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Preview of the stitched image")
                if let previewNote { Text(previewNote).font(.caption).foregroundStyle(.secondary) }
            } else if urls.count < 2 {
                Text("A live preview appears here.").foregroundStyle(.secondary)
            }
            if let result { ImageResultsView([result]) }
        }
        .acceptsFileDrops { urls.append(contentsOf: $0.filter { !urls.contains($0) }) }
        .onAppear { if DemoMode.isActive && urls.isEmpty { urls = ImageDemo.samples(); options.layout = .horizontal; options.spacing = 24; options.padding = 24; options.cornerRadius = 32 } }
        .task(id: PreviewKey(urls: urls, options: options)) { await updatePreview() }
    }

    private struct PreviewKey: Hashable { let urls: [URL]; let options: ImageStitchOperation.Options }

    private func updatePreview() async {
        guard urls.count >= 2 else { preview = nil; previewNote = nil; return }
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        let op = ImageStitchOperation(urls: urls, previewMaxPixel: options.removeOverlap && options.layout == .vertical ? 1400 : 700)
        let opts = options
        let out = await Task.detached(priority: .userInitiated) {
            try? await op.run(options: opts, context: JobContext(workspace: FileManager.default.temporaryDirectory) { _ in })
        }.value
        guard !Task.isCancelled else { return }
        preview = out.map { UIImage(cgImage: $0.image) }
        if let out, opts.layout == .vertical, opts.removeOverlap {
            let found = out.overlaps.filter { $0 > 0 }.count
            previewNote = found > 0 ? "Merged \(found) overlap\(found == 1 ? "" : "s")." : "No overlap found; images are stacked."
        } else { previewNote = nil }
    }

    private func run() async {
        error = nil; result = nil
        let op = ImageStitchOperation(urls: urls)
        do {
            let out = try await runner.run(op, options: options, title: "\(urls.count) images") {
                JobSummary("Stitched \(op.urls.count) images, \($0.image.width) × \($0.image.height)", outputs: $0.result.map { [$0.output] } ?? [])
            }
            result = out.result
            Haptics.success()
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}
