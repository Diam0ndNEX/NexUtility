import SwiftUI
import NexCore
import NexUI

<<<<<<< HEAD
/// Documents › Stamp Pages (page numbers and watermark).
=======
/// Documents › Page Numbers and Watermark.
>>>>>>> origin/main
public enum StampTool {
    public static let id = "documents.pdf-stamp"
    public static let info = ToolInfo(
        id: id,
<<<<<<< HEAD
        title: "Stamp Pages",
=======
        title: "Page Numbers and Watermark",
>>>>>>> origin/main
        subtitle: "Number pages (\"Page 1 of 10\") and stamp a text watermark, once or tiled",
        symbol: "number",
        category: .documents,
        keywords: ["pdf", "page numbers", "numbering", "bates", "watermark", "stamp", "confidential", "draft", "footer", "header"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { StampToolView() } }

    static var presets: [(String, StampOperation.Options)] {
        let numbers = StampOperation.Options()
        var draft = StampOperation.Options()
        draft.numbers = false; draft.watermark = true; draft.watermarkText = "DRAFT"; draft.watermarkHex = "#8E8E93"
        var confidential = StampOperation.Options()
        confidential.watermark = true; confidential.watermarkTile = true; confidential.watermarkSize = 28
        var cover = StampOperation.Options()
        cover.skipFirst = true; cover.format = .plain; cover.position = .bottomRight
        return [("Page 1 of N", numbers), ("Draft Watermark", draft), ("Confidential, Tiled", confidential), ("Numbers, Skip Cover", cover)]
    }
}

struct StampToolView: View {
    @State private var sources = DocsRun.demoSources(0)
    @State private var options = StampOperation.Options()
    @State private var color = Color.red
    @State private var result: DocsResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: "Stamp", canRun: !sources.isEmpty && (options.numbers || options.watermark), run: { await run() }) {
            DocsFileList(sources: $sources)
        } options: {
            Toggle("Page Numbers", isOn: $options.numbers)
            if options.numbers {
                Picker("Format", selection: $options.format) {
                    ForEach(StampOperation.NumberFormat.allCases) { Text($0.title).tag($0) }
                }
                Picker("Position", selection: $options.position) {
                    ForEach(StampOperation.Position.allCases) { Text($0.title).tag($0) }
                }
                Stepper("Start at \(options.startAt)", value: $options.startAt, in: 0...9999)
                Toggle("Skip First Page", isOn: $options.skipFirst)
                Stepper("Size \(Int(options.numberSize)) pt", value: $options.numberSize, in: 6...36)
            }
            Toggle("Watermark", isOn: $options.watermark)
            if options.watermark {
                TextField("Watermark Text", text: $options.watermarkText)
                ColorPicker("Colour", selection: $color, supportsOpacity: false)
                LabeledContent("Opacity \(Int(options.watermarkOpacity * 100))%") {
                    Slider(value: $options.watermarkOpacity, in: 0.05...1, step: 0.05)
                }
                Stepper("Size \(Int(options.watermarkSize)) pt", value: $options.watermarkSize, in: 12...200, step: 4)
                Picker("Angle", selection: $options.watermarkAngle) {
                    ForEach([0.0, 30, 45, 60, 90], id: \.self) { Text("\(Int($0))°").tag($0) }
                }
                Toggle("Tile Across the Page", isOn: $options.watermarkTile)
            }
            VStack(alignment: .leading, spacing: 4) {
<<<<<<< HEAD
                LabeledContent("Pages") {
                    TextField("all", text: $options.pages).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .multilineTextAlignment(.trailing)
                }
=======
                TextField("Pages", text: $options.pages).autocorrectionDisabled().textInputAutocapitalization(.never)
>>>>>>> origin/main
                Text("Pages that get a number or watermark: all, odd, 2-end…").font(.caption).foregroundStyle(.secondary)
            }
            DocsOutputSection(output: $options.output)
        } result: {
            DocsResultSection(toolID: StampTool.id, result: result, error: error,
                              emptyHint: "Pages are redrawn with the stamp on top; text stays selectable.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .onChange(of: color) { _, c in options.watermarkHex = ImagesToPDFToolView.hex(c) }
        .onAppear { color = Color(hex: options.watermarkHex) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                DocsPresetsMenu(toolID: StampTool.id, options: $options, builtIn: StampTool.presets)
            }
        }
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(StampOperation(sources: sources), options: options, title: DocsRun.title(sources))
    }
}
