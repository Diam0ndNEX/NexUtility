import SwiftUI
import NexCore
import NexUI

/// Media › Photo Enhance (restore, denoise, sharpen, colorize, upscale).
public enum EnhanceTool {
    public static let id = "media.enhance"
    public static let info = ToolInfo(
        id: id,
        title: "Photo Enhance",
        subtitle: "Restore old photos, denoise, sharpen, colorize black-and-white photos and upscale up to 8K, on device",
        symbol: "wand.and.stars",
        category: .media,
        keywords: ["enhance", "restore", "old photo", "scratches", "dust", "denoise", "noise", "grain", "sharpen", "deblur", "blur",
                   "colorize", "colourise", "black and white", "upscale", "upscaler", "super resolution", "esrgan", "8k", "4k", "ai"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { EnhanceView() } }
}

struct EnhanceView: View {
    @State private var urls: [URL] = []
    @State private var options = EnhanceOperation.Options()
    @State private var results: [ImageResult] = []
    @State private var compare: (before: UIImage, after: UIImage)?
    @State private var error: String?
    @State private var store = ModelStore.shared

    private var needsColorizer: Bool { options.mode == .colorize && store.state(.colorizer) != .ready }

    var body: some View {
        ToolScreen(runTitle: options.mode.title, canRun: !urls.isEmpty && !needsColorizer, run: { await run() }) {
            Picker("Mode", selection: $options.mode) {
                ForEach(EnhanceOperation.Mode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.menu)
            .onChange(of: options.mode) { results = []; compare = nil }
            Text(options.mode.detail).font(.callout).foregroundStyle(.secondary)
            if needsColorizer {
                ModelRow(model: .colorizer, store: store)
            }
            ImagePickerBar(urls: $urls, kinds: [.images]) { results = []; compare = nil }
            ImageStrip(urls: $urls) { results = []; compare = nil }
        } options: {
            if options.mode.usesStrength {
                ValueSlider("Strength", value: $options.strength, in: 0...1, step: 0.05) { "\(Int(($0 * 100).rounded()))%" }
            }
            if options.mode == .upscale {
                Picker("Size", selection: $options.upscale) {
                    ForEach(EnhanceOperation.UpscaleTarget.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Use AI upscaler", isOn: $options.useAI)
                if options.useAI && store.state(.upscaler) != .ready {
                    Text("Without the model, photos are enlarged with Lanczos resampling and light sharpening.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let first = urls.first {
                    let size = ImageIOKit.orientedSize(url: first)
                    if size.width > 0 {
                        let out = options.upscale.size(for: size)
                        LabeledContent("Result", value: "\(Int(out.width)) × \(Int(out.height))")
                    }
                }
            }
            if options.mode == .restore {
                Toggle("Colorize black-and-white photos", isOn: $options.colorizeRestored)
            }
            if options.mode == .colorize || (options.mode == .restore && options.colorizeRestored) {
                ValueSlider("Colour", value: $options.saturation, in: 0.3...1.6, step: 0.05) { "\(Int(($0 * 100).rounded()))%" }
            }
            Picker("Format", selection: $options.format) {
                Text("Same as original").tag(ImageFormat?.none)
                ForEach([ImageFormat.jpeg, .heic, .png, .webp].filter(\.isWritable)) { Text($0.title).tag(ImageFormat?.some($0)) }
            }
            if options.format?.isLossy ?? true {
                ValueSlider("Quality", value: $options.quality, in: 0.5...1, step: 0.01) { "\(Int(($0 * 100).rounded()))" }
            }
            OptionGroup("AI models") {
                ForEach(EnhanceModel.allCases) { ModelRow(model: $0, store: store) }
                Text("Models are downloaded once (from Hugging Face) and run fully on device. Photos never leave the device.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: EnhanceTool.id)
            if let compare {
                CompareSlider(before: compare.before, after: compare.after)
                    .frame(height: 380)
            }
            ImageResultsView(results)
        }
        .acceptsFileDrops { urls.append(contentsOf: $0.filter { !urls.contains($0) }) }
        .onAppear {
            if DemoMode.isActive && urls.isEmpty { urls = Array(ImageDemo.samples().prefix(1)); options.mode = .restore }
        }
    }

    private func run() async {
        error = nil; results = []; compare = nil
        let mode = options.mode.title.lowercased()
        let source = urls.first
        do {
            results = try await JobRunner.shared.run(EnhanceOperation(urls: urls), options: options,
                                                     title: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) photos",
                                                     background: true) {
                JobSummary("\($0.count) photo\($0.count == 1 ? "" : "s"): \(mode)", outputs: $0.map(\.output))
            }
            if let source, let out = results.first?.output,
               let before = await ThumbnailView.load(source, pixels: 1600),
               let after = await ThumbnailView.load(out, pixels: 1600) {
                compare = (before, after)
            }
            Haptics.success()
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}

/// Download / delete row for one optional model.
struct ModelRow: View {
    let model: EnhanceModel
    let store: ModelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.title).font(.subheadline.weight(.medium))
                    Text(model.licence).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                switch store.state(model) {
                case .missing, .failed:
                    Button("Get \(ByteCountFormatter.string(fromByteCount: model.downloadSize, countStyle: .file))") { store.download(model) }
                        .buttonStyle(.bordered)
                case .downloading:
                    Button("Cancel", role: .cancel) { store.cancel(model) }
                case .preparing:
                    ProgressView()
                case .ready:
                    Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
                    Button(role: .destructive) { store.delete(model) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete \(model.title)")
                }
            }
            switch store.state(model) {
            case .downloading(let p): ProgressView(value: p)
            case .preparing: Text("Verifying and preparing the model…").font(.caption).foregroundStyle(.secondary)
            case .failed(let message): Text(message).font(.caption).foregroundStyle(.red)
            default: EmptyView()
            }
        }
    }
}
