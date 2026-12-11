import SwiftUI
import NexCore
import NexUI

/// Documents › Flatten PDF.
public enum FlattenTool {
    public static let id = "documents.pdf-flatten"
    public static let info = ToolInfo(
        id: id,
        title: "Flatten PDF",
        subtitle: "Burn annotations and filled-in forms into the pages so they can't change",
        symbol: "square.3.layers.3d.down.right",
        category: .documents,
        keywords: ["pdf", "flatten", "forms", "annotations", "fields", "burn in", "lock form", "signature", "comments"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { FlattenToolView() } }
}

struct FlattenToolView: View {
    @State private var sources = DocsRun.demoSources(0)
    @State private var options = FlattenOperation.Options()
    @State private var result: DocsResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: "Flatten", canRun: !sources.isEmpty, run: { await run() }) {
            DocsFileList(sources: $sources)
        } options: {
            DocsOutputSection(output: $options.output)
        } result: {
            DocsResultSection(toolID: FlattenTool.id, result: result, error: error,
                              emptyHint: "Filled forms, highlights, notes and drawings become part of the page.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(FlattenOperation(sources: sources), options: options, title: DocsRun.title(sources))
    }
}
