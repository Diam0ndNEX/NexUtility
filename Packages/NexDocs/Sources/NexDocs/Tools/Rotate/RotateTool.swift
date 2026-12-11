import SwiftUI
import NexCore
import NexUI

/// Documents › Rotate Pages.
public enum RotateTool {
    public static let id = "documents.pdf-rotate"
    public static let info = ToolInfo(
        id: id,
        title: "Rotate Pages",
        subtitle: "Turn all or chosen pages of one or many PDFs",
        symbol: "rotate.right",
        category: .documents,
        keywords: ["pdf", "rotate", "turn", "orientation", "landscape", "portrait", "upside down", "flip"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { RotateToolView() } }
}

struct RotateToolView: View {
    @State private var sources = DocsRun.demoSources(0)
    @State private var options = RotateOperation.Options()
    @State private var result: DocsResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: "Rotate", canRun: !sources.isEmpty, run: { await run() }) {
            DocsFileList(sources: $sources)
        } options: {
            Picker("Turn", selection: $options.angle) {
                ForEach(RotateOperation.Angle.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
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
                Text("all, odd, even or ranges like 2-5, 9").font(.caption).foregroundStyle(.secondary)
            }
            DocsOutputSection(output: $options.output)
        } result: {
            DocsResultSection(toolID: RotateTool.id, result: result, error: error,
                              emptyHint: "Add PDFs. For page-by-page turning use the PDF Workbench.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { DocsPresetsMenu(toolID: RotateTool.id, options: $options) }
        }
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(RotateOperation(sources: sources), options: options, title: DocsRun.title(sources))
    }
}
