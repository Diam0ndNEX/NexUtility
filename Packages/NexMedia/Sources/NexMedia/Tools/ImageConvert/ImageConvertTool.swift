import SwiftUI
import NexCore
import NexUI

/// Media › Image Converter and Compressor.
public enum ImageConvertTool {
    public static let id = "media.image-convert"

    public static let info = ToolInfo(
        id: id,
        title: "Image Converter",
        subtitle: "Batch convert and compress HEIC, JPG, PNG, WebP, TIFF and more, with size targets",
        symbol: "photo.stack",
        category: .media,
        keywords: ["convert", "compress", "heic", "jpg", "jpeg", "png", "webp", "avif", "tiff", "bmp", "gif", "pdf",
                   "image", "photo", "shrink", "reduce", "quality", "batch", "format", "resize", "optimize"]
    )

    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ImageConvertView(mode: .convert) } }

    static var builtInPresets: [(String, ImageConvertOperation.Options)] {
        var web = ImageConvertOperation.Options()
        web.format = ImageFormat.webp.isWritable ? .webp : .jpeg
        web.resize = .longestSide(1600); web.quality = 0.8; web.metadata = .stripPrivate
        var email = ImageConvertOperation.Options()
        email.format = .jpeg; email.resize = .longestSide(1280); email.targetKB = 300; email.metadata = .stripPrivate
        var heic = ImageConvertOperation.Options()
        heic.format = .jpeg; heic.quality = 0.92; heic.metadata = .keep
        var png = ImageConvertOperation.Options()
        png.format = .png; png.metadata = .stripAll
        var small = ImageConvertOperation.Options()
        small.format = .heic; small.quality = 0.6; small.metadata = .keep
        return [("Web (WebP, 1600 px)", web), ("Email (JPG under 300 KB)", email), ("HEIC to JPG, keep quality", heic),
                ("Lossless PNG", png), ("Smallest HEIC", small)]
    }
}

/// Shared by Image Converter and Resize Image (Resize opens with resizing first and a size target ready).
struct ImageConvertView: View {
    enum Mode { case convert, resize }
    let mode: Mode

    @State private var urls: [URL] = []
    @State private var options = ImageConvertOperation.Options()
    @State private var sameFormat = false
    @State private var useTarget = false
    @State private var targetKB = 500
    @State private var results: [ImageResult] = []
    @State private var error: String?
    @State private var estimate: String?
    @State private var compare: (UIImage, UIImage)?
    @State private var runner = JobRunner.shared

    private var toolID: String { mode == .convert ? ImageConvertTool.id : ImageResizeTool.id }

    var body: some View {
        ToolScreen(runTitle: urls.count > 1 ? "Convert \(urls.count) Images" : "Convert", canRun: !urls.isEmpty, run: { await run() }) {
            ImagePickerBar(urls: $urls) { results = []; compare = nil }
            ImageStrip(urls: $urls) { results = []; compare = nil }
            if urls.isEmpty {
                Text(mode == .convert ? "Pick photos, images or PDFs. HEIC, JPG, PNG, WebP, AVIF, TIFF, GIF, BMP, RAW and PDF pages are read."
                                      : "Pick images to resize to exact pixels or to an exact file size.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } options: {
            PresetMenu(toolID: toolID, builtIn: ImageConvertTool.builtInPresets, options: $options)
            if mode == .resize { resizeSection }
            Picker("Format", selection: Binding(get: { sameFormat ? nil : options.format }, set: { sameFormat = $0 == nil; options.format = $0 })) {
                Text("Same as original").tag(ImageFormat?.none)
                ForEach(ImageFormat.writable) { Text($0.title).tag(ImageFormat?.some($0)) }
            }
            let format = options.format ?? .jpeg
            if format.isLossy || sameFormat {
                if format == .webp { Toggle("Lossless", isOn: $options.lossless) }
                if !options.lossless {
                    ValueSlider("Quality", value: $options.quality, in: 0.05...1, step: 0.01) { "\(Int(($0 * 100).rounded()))" }
                }
            }
            Toggle("Limit file size", isOn: $useTarget)
            if useTarget {
                PixelField(label: "At most", value: $targetKB, suffix: "KB")
            }
            if let estimate { Label(estimate, systemImage: "gauge.with.dots.needle.33percent").font(.caption).foregroundStyle(.secondary) }
            if mode == .convert { resizeSection }
            Picker("Metadata", selection: $options.metadata) {
                ForEach(MetadataPolicy.allCases) { Text($0.title).tag($0) }
            }
            Text(options.metadata.detail).font(.caption).foregroundStyle(.secondary)
            Picker("Colour profile", selection: $options.colorProfile) {
                ForEach(ColorProfileOption.allCases) { Text($0.title).tag($0) }
            }
            if !format.supportsAlpha || isPad {
                HexColorPicker(format.supportsAlpha ? "Padding colour" : "Background (replaces transparency)", hex: $options.background)
            }
            if isPad && format.supportsAlpha { Toggle("Transparent padding", isOn: $options.padTransparent) }
            if format == .jpeg { Toggle("Progressive JPG", isOn: $options.progressive) }
            Toggle("Sharpen after resizing", isOn: $options.sharpen)
            Toggle("Keep animation (GIF, WebP, PNG)", isOn: $options.keepAnimation)
            TextField("File name", text: $options.nameTemplate)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            Text("{name} original name, {n} number, {date} today, {w} and {h} size").font(.caption).foregroundStyle(.secondary)
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: toolID)
            if let compare {
                CompareSlider(before: compare.0, after: compare.1)
                    .frame(maxHeight: 420)
                    .listRowInsets(EdgeInsets())
            }
            ImageResultsView(results)
            if results.isEmpty && error == nil && runner.activeJobs.allSatisfy({ $0.toolID != toolID }) {
                Text("Results are saved to Files › NexUtility › NexUtility Output › \(options.outputSubfolder).")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .acceptsFileDrops { dropped in urls.append(contentsOf: dropped.filter { !urls.contains($0) }); results = [] }
        .onAppear(perform: setUp)
        .onChange(of: useTarget) { options.targetKB = useTarget ? targetKB : nil }
        .onChange(of: targetKB) { if useTarget { options.targetKB = targetKB } }
        .onChange(of: options) { syncFromOptions() }
        .task(id: EstimateKey(urls: urls.first, options: options)) { await updateEstimate() }
    }

    private var isPad: Bool {
        if case .exact(_, _, .pad) = options.resize { return true }
        return false
    }

    @ViewBuilder private var resizeSection: some View {
        ResizeEditor(spec: $options.resize, allowNone: mode == .convert)
        if options.resize != .none { Toggle("Allow enlarging", isOn: $options.allowUpscale) }
    }

    private func setUp() {
        if DemoMode.isActive && urls.isEmpty { urls = ImageDemo.samples() }
        guard mode == .resize, options.resize == .none else { return }
        options.resize = .longestSide(1920)
        options.format = nil
        sameFormat = true
        options.outputSubfolder = "Resized"
        options.nameTemplate = "{name} {w}x{h}"
    }

    private func syncFromOptions() {
        if let kb = options.targetKB { useTarget = true; targetKB = kb } else if useTarget { useTarget = false }
        sameFormat = options.format == nil
    }

    private struct EstimateKey: Hashable { let urls: URL?; let options: ImageConvertOperation.Options }

    /// Encodes the first image with the current settings to show its size (debounced).
    private func updateEstimate() async {
        estimate = nil
        guard let first = urls.first else { return }
        try? await Task.sleep(nanoseconds: 450_000_000)
        guard !Task.isCancelled else { return }
        let opts = options
        let text: String? = await Task.detached(priority: .utility) {
            guard let item = ImageItem.expand([first]).first else { return nil }
            let size = item.size()
            guard size.width * size.height < 60_000_000 else { return nil }
            let format = ImageConvertOperation.outputFormat(for: item, options: opts)
            guard opts.targetKB == nil, let image = try? ImageConvertOperation.prepare(item, format: format, options: opts),
                  let data = try? ImageIOKit.encode(image, as: format, options: .init(quality: opts.quality, lossless: opts.lossless,
                                                                                    progressive: opts.progressive)) else { return nil }
            let input = MediaOutput.fileSize(first)
            let change = input > 0 ? " (\(ImageResultsView.percent(1 - Double(data.count) / Double(input))))" : ""
            return "First image: \(image.width) × \(image.height), about \(ByteFormat.string(Int64(data.count)))\(change)"
        }.value
        if !Task.isCancelled { estimate = text }
    }

    private func run() async {
        error = nil; results = []; compare = nil
        let items = ImageItem.expand(urls)
        let op = ImageConvertOperation(items: items, toolID: toolID)
        do {
            let r = try await runner.run(op, options: options, title: items.count == 1 ? items[0].displayName : "\(items.count) images") { r in
                let saved = r.reduce(Int64(0)) { $0 + $1.inputBytes } - r.reduce(Int64(0)) { $0 + $1.outputBytes }
                return JobSummary("Converted \(r.count) image\(r.count == 1 ? "" : "s")" + (saved > 0 ? ", saved \(ByteFormat.string(saved))" : ""),
                                  outputs: r.map(\.output))
            }
            results = r
            if r.count == 1, let item = items.first {
                compare = await Task.detached(priority: .userInitiated) { () -> (UIImage, UIImage)? in
                    guard let a = try? item.load(maxPixel: 1600), let b = try? ImageIOKit.image(url: r[0].output, maxPixel: 1600) else { return nil }
                    return (UIImage(cgImage: a), UIImage(cgImage: b))
                }.value
            }
            Haptics.success()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Media › Resize Image: the converter opened on its resize controls.
public enum ImageResizeTool {
    public static let id = "media.image-resize"
    public static let info = ToolInfo(
        id: id,
        title: "Resize Image",
        subtitle: "Resize to exact pixels, a percentage, megapixels or an exact file size",
        symbol: "arrow.up.left.and.down.right.magnifyingglass",
        category: .media,
        keywords: ["resize", "scale", "dimensions", "pixels", "width", "height", "file size", "kb", "mb", "shrink", "enlarge", "crop", "pad"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ImageConvertView(mode: .resize) } }
}
