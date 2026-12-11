import SwiftUI
import NexCore
import NexUI

/// Media › Watermark.
public enum WatermarkTool {
    public static let id = "media.watermark"
    public static let info = ToolInfo(
        id: id,
        title: "Watermark",
        subtitle: "Add a text or logo watermark to many images at once, placed or tiled",
        symbol: "c.circle",
        category: .media,
        keywords: ["watermark", "copyright", "logo", "stamp", "signature", "brand", "text on image", "tile", "protect"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { WatermarkView() } }

    /// Keeps a copy of the logo in Application Support so presets can reuse it.
    static func storeLogo(_ url: URL) -> URL? {
        let folder = NexPaths.appSupport.appendingPathComponent("WatermarkLogos", isDirectory: true)
        if url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL { return url }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = NexPaths.uniqueURL(in: folder, fileName: url.lastPathComponent)
        return SecurityScoped.access(url) { (try? FileManager.default.copyItem(at: url, to: dest)) != nil ? dest : nil }
    }

    static var builtInPresets: [(String, WatermarkOperation.Options)] {
        let corner = WatermarkOperation.Options()
        var tiled = WatermarkOperation.Options()
        tiled.tile = true; tiled.rotation = 30; tiled.opacity = 0.25; tiled.sizePercent = 4; tiled.shadow = false
        var centre = WatermarkOperation.Options()
        centre.position = .center; centre.sizePercent = 9; centre.opacity = 0.35
        return [("Corner signature", corner), ("Tiled diagonal (proof)", tiled), ("Large centre", centre)]
    }
}

struct WatermarkView: View {
    @State private var urls: [URL] = []
    @State private var logoURLs: [URL] = []
    @State private var options = WatermarkOperation.Options()
    @State private var preview: UIImage?
    @State private var results: [ImageResult] = []
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: urls.count > 1 ? "Watermark \(urls.count) Images" : "Watermark", canRun: !urls.isEmpty, run: { await run() }) {
            ImagePickerBar(urls: $urls) { results = [] }
            ImageStrip(urls: $urls) { results = [] }
            TextField("Watermark text", text: $options.text)
        } options: {
            PresetMenu(toolID: WatermarkTool.id, builtIn: WatermarkTool.builtInPresets, options: $options)
            OptionGroup("Text") {
                Toggle("Bold", isOn: $options.bold)
                HexColorPicker("Colour", hex: $options.color)
                ValueSlider("Size", value: $options.sizePercent, in: 1...25, step: 0.5) { String(format: "%.1f%%", $0) }
            }
            OptionGroup("Logo") {
                if let logo = logoURLs.first {
                    HStack {
                        ThumbnailView(url: logo, size: 40)
                        Text(logo.lastPathComponent).lineLimit(1)
                        Spacer()
                        Button("Remove", role: .destructive) { logoURLs = [] }.buttonStyle(.borderless)
                    }
                    ValueSlider("Logo width", value: $options.logoPercent, in: 3...80) { "\(Int($0))%" }
                } else {
                    ImagePickerBar(urls: $logoURLs, multiple: false, kinds: [.images])
                }
            }
            OptionGroup("Placement") {
                Toggle("Tile over the whole image", isOn: $options.tile)
                if options.tile {
                    ValueSlider("Gap", value: $options.tileGapPercent, in: 0...50) { "\(Int($0))%" }
                } else {
                    PositionGrid(selection: $options.position)
                    ValueSlider("Margin", value: $options.marginPercent, in: 0...20, step: 0.5) { String(format: "%.1f%%", $0) }
                }
                ValueSlider("Rotation", value: $options.rotation, in: -90...90) { "\(Int($0))°" }
                ValueSlider("Opacity", value: $options.opacity, in: 0.05...1, step: 0.05) { "\(Int(($0 * 100).rounded()))%" }
                Toggle("Shadow", isOn: $options.shadow)
            }
            OptionGroup("Output") {
                Picker("Metadata", selection: $options.metadata) { ForEach(MetadataPolicy.allCases) { Text($0.title).tag($0) } }
            }
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: WatermarkTool.id)
            if let preview, results.isEmpty {
                Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 460).frame(maxWidth: .infinity)
                    .accessibilityLabel("Watermark preview")
            } else if urls.isEmpty {
                Text("Pick images to see a live preview.").foregroundStyle(.secondary)
            }
            ImageResultsView(results)
        }
        .acceptsFileDrops { urls.append(contentsOf: $0.filter { !urls.contains($0) }) }
        .onAppear { if DemoMode.isActive && urls.isEmpty { urls = Array(ImageDemo.samples().prefix(1)) } }
        .onChange(of: logoURLs) {
            guard let picked = logoURLs.first else { options.logoPath = nil; return }
            options.logoPath = WatermarkTool.storeLogo(picked)?.path
        }
        .onChange(of: options.logoPath) {
            let stored = options.logoPath.map { URL(fileURLWithPath: $0) }
            if logoURLs.first?.path != stored?.path { logoURLs = stored.map { [$0] } ?? [] }
        }
        .task(id: PreviewKey(url: urls.first, options: options)) { await updatePreview() }
    }

    private struct PreviewKey: Hashable { let url: URL?; let options: WatermarkOperation.Options }

    private func updatePreview() async {
        guard let first = urls.first else { preview = nil; return }
        try? await Task.sleep(nanoseconds: 150_000_000)
        guard !Task.isCancelled else { return }
        let opts = options
        let logoURL = logoURLs.first
        let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let item = ImageItem.expand([first]).first, let base = try? item.load(maxPixel: 1400) else { return nil }
            let logo = logoURL.flatMap { try? ImageIOKit.image(url: $0, maxPixel: 800) }
            return (try? WatermarkOperation.apply(to: base, options: opts, logo: logo)).map { UIImage(cgImage: $0) }
        }.value
        if !Task.isCancelled { preview = img }
    }

    private func run() async {
        error = nil; results = []
        let items = ImageItem.expand(urls)
        do {
            results = try await JobRunner.shared.run(WatermarkOperation(items: items), options: options,
                                                     title: items.count == 1 ? items[0].displayName : "\(items.count) images") {
                JobSummary("Watermarked \($0.count) image\($0.count == 1 ? "" : "s")", outputs: $0.map(\.output))
            }
            Haptics.success()
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}

/// 3 × 3 buttons to choose an anchor.
struct PositionGrid: View {
    @Binding var selection: GridPosition
    var body: some View {
        HStack {
            Text("Position")
            Spacer()
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(0..<3) { row in
                    GridRow {
                        ForEach(0..<3) { col in
                            let p = GridPosition.allCases[row * 3 + col]
                            Button { selection = p } label: {
                                Image(systemName: p.symbol)
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 34, height: 28)
                                    .background(selection == p ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.tertiary),
                                                in: RoundedRectangle(cornerRadius: 6))
                                    .foregroundStyle(selection == p ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(p.rawValue)
                            .accessibilityAddTraits(selection == p ? .isSelected : [])
                        }
                    }
                }
            }
        }
    }
}
