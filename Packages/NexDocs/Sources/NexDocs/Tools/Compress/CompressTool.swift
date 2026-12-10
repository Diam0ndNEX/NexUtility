import SwiftUI
import NexCore
import NexUI

/// Documents › Compress PDF.
public enum CompressTool {
    public static let id = "documents.pdf-compress"
    public static let info = ToolInfo(
        id: id,
        title: "Compress PDF",
        subtitle: "Make PDFs smaller without losing text: levels, custom DPI or a target size",
        symbol: "arrow.down.right.and.arrow.up.left",
        category: .documents,
        keywords: ["pdf", "compress", "shrink", "reduce", "smaller", "size", "optimize", "email", "mb", "dpi", "jpeg", "grayscale"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { CompressToolView() } }

    static var presets: [(String, CompressOperation.Options)] {
        var mail = CompressOperation.Options()
        mail.targetMB = 10
        var screen = CompressOperation.Options()
        screen.level = .strong
        var archive = CompressOperation.Options()
        archive.level = .custom; archive.dpi = 200; archive.quality = 0.75; archive.removeMetadata = true
        var smallest = CompressOperation.Options()
        smallest.level = .custom; smallest.dpi = 96; smallest.quality = 0.45; smallest.grayscale = true
        return [("Email (under 10 MB)", mail), ("Screen Reading", screen), ("Archive (200 DPI)", archive), ("Smallest (grayscale)", smallest)]
    }
}

struct CompressToolView: View {
    @State private var sources = DocsRun.demoSources()
    @State private var options = CompressOperation.Options()
    @State private var useTarget = false
    @State private var result: DocsResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: "Compress", canRun: !sources.isEmpty, run: { await run() }) {
            DocsFileList(sources: $sources)
        } options: {
            Picker("Level", selection: $options.level) {
                ForEach(CompressOperation.Level.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(options.level.detail).font(.caption).foregroundStyle(.secondary)
            if options.level == .custom {
                Picker("Scanned Pages", selection: $options.dpi) {
                    ForEach([300.0, 200, 150, 120, 96, 72], id: \.self) { Text("\(Int($0)) DPI").tag($0) }
                }
                LabeledContent("Image Quality \(Int(options.quality * 100))%") {
                    Slider(value: $options.quality, in: 0.2...0.95, step: 0.05)
                }
            }
            if options.level == .custom || options.level == .strong {
                Toggle("Grayscale Scans", isOn: $options.grayscale)
            }
            Toggle("Target Size", isOn: $useTarget)
            if useTarget {
                Stepper(String(format: "Under %.1f MB", options.targetMB), value: $options.targetMB, in: 0.5...200, step: 0.5)
            }
            Toggle("Remove Metadata", isOn: $options.removeMetadata)
            Toggle("Skip Files That Don't Shrink", isOn: $options.skipIfBigger)
            DocsOutputSection(output: $options.output)
        } result: {
            DocsResultSection(toolID: CompressTool.id, result: result, error: error,
                              emptyHint: "Add PDFs. Text and vector art stay sharp; images and scans get smaller.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .onChange(of: useTarget) { _, on in options.targetMB = on ? max(options.targetMB, 5) : 0 }
        .onChange(of: options) { _, o in if (o.targetMB > 0) != useTarget { useTarget = o.targetMB > 0 } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                DocsPresetsMenu(toolID: CompressTool.id, options: $options, builtIn: CompressTool.presets)
            }
        }
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(CompressOperation(sources: sources), options: options,
                                            title: DocsRun.title(sources), long: true)
    }
}
