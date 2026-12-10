import SwiftUI
import NexCore
import NexUI

/// Documents › N-up Layout.
public enum NUpTool {
    public static let id = "documents.pdf-nup"
    public static let info = ToolInfo(
        id: id,
        title: "N-up Layout",
        subtitle: "Put 2, 4, 6 or 9 pages on one sheet for handouts and saving paper",
        symbol: "rectangle.split.2x2",
        category: .documents,
        keywords: ["pdf", "n-up", "2-up", "4-up", "multiple pages per sheet", "handout", "booklet", "print", "imposition"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { NUpToolView() } }
}

struct NUpToolView: View {
    @State private var sources = DocsRun.demoSources(0)
    @State private var options = NUpOperation.Options()
    @State private var result: DocsResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: "Make Sheets", canRun: !sources.isEmpty, run: { await run() }) {
            DocsFileList(sources: $sources)
        } options: {
            Picker("Pages per Sheet", selection: $options.perSheet) {
                ForEach([2, 4, 6, 9], id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Sheet", selection: $options.sheet) {
                ForEach(NUpOperation.Sheet.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Page Borders", isOn: $options.borders)
            Stepper("Margin \(Int(options.marginMM)) mm", value: $options.marginMM, in: 0...30)
            DocsOutputSection(output: $options.output, tokens: "{name} {count} {date}")
        } result: {
            DocsResultSection(toolID: NUpTool.id, result: result, error: error, emptyHint: "Add a PDF to lay out.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { DocsPresetsMenu(toolID: NUpTool.id, options: $options) }
        }
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(NUpOperation(sources: sources), options: options, title: DocsRun.title(sources))
    }
}
