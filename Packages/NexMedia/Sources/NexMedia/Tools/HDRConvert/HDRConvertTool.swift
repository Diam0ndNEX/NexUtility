import SwiftUI
import NexCore
import NexUI

/// Media › HDR Photo Converter.
public enum HDRConvertTool {
    public static let id = "media.hdr-convert"
    public static let info = ToolInfo(
        id: id,
        title: "HDR Photo Converter",
        subtitle: "Tone map HDR photos to SDR for apps that show them badly, or give SDR photos HDR highlights",
        symbol: "sun.max.trianglebadge.exclamationmark",
        category: .media,
        keywords: ["hdr", "sdr", "tone map", "gain map", "brightness", "highlights", "pq", "dolby", "too bright", "instagram hdr"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { HDRConvertView() } }
}

struct HDRConvertView: View {
    @State private var urls: [URL] = []
    @State private var options = HDRConvertOperation.Options()
    @State private var headrooms: [URL: Double] = [:]
    @State private var results: [ImageResult] = []
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: options.direction == .toSDR ? "Convert to SDR" : "Convert to HDR", canRun: !urls.isEmpty, run: { await run() }) {
            Picker("Direction", selection: $options.direction) {
                ForEach(HDRConvertOperation.Direction.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            ImagePickerBar(urls: $urls, kinds: [.images]) { results = [] }
            ImageStrip(urls: $urls) { results = [] }
            ForEach(urls, id: \.self) { url in
                if let h = headrooms[url] {
                    LabeledContent(url.lastPathComponent) {
                        Text(h > 1.01 ? String(format: "HDR, %.1f× headroom", h) : "SDR").foregroundStyle(h > 1.01 ? .orange : .secondary)
                    }
                    .font(.caption)
                }
            }
            if urls.isEmpty {
                Text(options.direction == .toSDR
                     ? "HDR photos from iPhone can look washed out or too bright in some apps and on other devices. Converting bakes the highlights into a normal photo."
                     : "Adds a gain map so bright parts glow on HDR screens, while SDR screens show the original look.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } options: {
            if options.direction == .toSDR {
                Picker("Format", selection: $options.sdrFormat) {
                    ForEach([ImageFormat.jpeg, .heic, .png].filter(\.isWritable)) { Text($0.title).tag($0) }
                }
            } else {
                Picker("Output", selection: $options.hdrOutput) {
                    ForEach(HDRConvertOperation.HDROutput.allCases) { Text($0.title).tag($0) }
                }
                ValueSlider("Highlight boost", value: $options.headroom, in: 1.5...8, step: 0.5) { String(format: "%.1f×", $0) }
                ValueSlider("Starts at", value: $options.threshold, in: 0.3...0.9, step: 0.05) { "\(Int(($0 * 100).rounded()))% brightness" }
            }
            if options.sdrFormat != .png || options.direction == .toHDR {
                ValueSlider("Quality", value: $options.quality, in: 0.5...1, step: 0.01) { "\(Int(($0 * 100).rounded()))" }
            }
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: HDRConvertTool.id)
            if let first = results.first {
                // SwiftUI shows HDR content on HDR screens when allowed.
                AsyncHDRImage(url: first.output).frame(maxHeight: 360)
            }
            ImageResultsView(results)
        }
        .acceptsFileDrops { urls.append(contentsOf: $0.filter { !urls.contains($0) }) }
        .onAppear { if DemoMode.isActive && urls.isEmpty { urls = Array(ImageDemo.samples().prefix(1)); options.direction = .toHDR } }
        .task(id: urls) {
            for url in urls where headrooms[url] == nil {
                let h = await Task.detached(priority: .utility) { SecurityScoped.access(url) { HDRConvertOperation.headroom(of: url) } }.value
                headrooms[url] = h
            }
        }
    }

    private func run() async {
        error = nil; results = []
        let dir = options.direction.title
        do {
            results = try await JobRunner.shared.run(HDRConvertOperation(urls: urls), options: options,
                                                     title: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) photos") {
                JobSummary("Converted \($0.count) photo\($0.count == 1 ? "" : "s") (\(dir))", outputs: $0.map(\.output))
            }
            Haptics.success()
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}

/// Shows an image file with HDR allowed.
struct AsyncHDRImage: View {
    let url: URL
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().allowedDynamicRange(.high)
            } else { ProgressView() }
        }
        .task(id: url) {
            image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { return nil }
                return UIImage(data: data)
            }.value
        }
    }
}
