import SwiftUI
import NexCore
import NexUI

/// Documents › Extract Pages.
public enum ExtractTool {
    public static let id = "documents.pdf-extract"
    public static let info = ToolInfo(
        id: id,
        title: "Extract Pages",
        subtitle: "Save chosen pages as a new PDF, a PDF per page, or PNG, JPEG and HEIC images",
        symbol: "doc.viewfinder",
        category: .documents,
        keywords: ["pdf", "extract", "pages", "export", "images", "png", "jpg", "jpeg", "heic", "convert", "pdf to image", "dpi"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ExtractToolView() } }

    static var presets: [(String, ExtractOperation.Options)] {
        var images = ExtractOperation.Options()
        images.pages = "all"; images.mode = .images; images.imageFormat = .png; images.dpi = 150
        var print = ExtractOperation.Options()
        print.pages = "all"; print.mode = .images; print.imageFormat = .jpeg; print.dpi = 300; print.quality = 0.9
        var first = ExtractOperation.Options()
        first.pages = "1"
        return [("All Pages as PNG", images), ("Print Quality JPEG (300 DPI)", print), ("First Page Only", first)]
    }
}

struct ExtractToolView: View {
    @State private var sources = DocsRun.demoSources(0)
    @State private var options = ExtractOperation.Options()
    @State private var result: DocsResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: "Extract", canRun: !sources.isEmpty && !options.pages.isEmpty, run: { await run() }) {
            DocsFileList(sources: $sources)
            VStack(alignment: .leading, spacing: 4) {
<<<<<<< HEAD
                LabeledContent("Pages") {
                    TextField("all", text: $options.pages)
                        .multilineTextAlignment(.trailing)
                }
=======
                TextField("Pages", text: $options.pages)
>>>>>>> origin/main
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Text("For example 1-3, 7, 10-end, odd, even or all").font(.caption).foregroundStyle(.secondary)
            }
        } options: {
            Picker("Save As", selection: $options.mode) {
                ForEach(ExtractOperation.Mode.allCases) { Text($0.title).tag($0) }
            }
            if options.mode == .images {
                Picker("Format", selection: $options.imageFormat) {
                    ForEach(DocImageFormat.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Resolution", selection: $options.dpi) {
                    ForEach([72.0, 150, 200, 300, 600], id: \.self) { Text("\(Int($0)) DPI").tag($0) }
                }
                if options.imageFormat != .png {
                    LabeledContent("Quality \(Int(options.quality * 100))%") {
                        Slider(value: $options.quality, in: 0.3...1, step: 0.05)
                    }
                }
            }
            DocsOutputSection(output: $options.output, allowReplace: false, tokens: "{name} {n} {page} {start} {end}")
        } result: {
            DocsResultSection(toolID: ExtractTool.id, result: result, error: error, emptyHint: "Add a PDF and type the pages you want.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                DocsPresetsMenu(toolID: ExtractTool.id, options: $options, builtIn: ExtractTool.presets)
            }
        }
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(ExtractOperation(sources: sources), options: options, title: DocsRun.title(sources),
                                            long: options.mode == .images)
    }
}
