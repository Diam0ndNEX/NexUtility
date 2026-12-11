import SwiftUI
import NexCore
import NexUI

/// Documents › Crop Margins.
public enum CropTool {
    public static let id = "documents.pdf-crop"
    public static let info = ToolInfo(
        id: id,
        title: "Crop Margins",
        subtitle: "Trim white borders automatically or cut fixed margins from PDF pages",
        symbol: "crop",
        category: .documents,
        keywords: ["pdf", "crop", "trim", "margins", "white space", "border", "cut", "reading", "e-reader"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { CropToolView() } }
}

struct CropToolView: View {
    @State private var sources = DocsRun.demoSources(0)
    @State private var options = CropOperation.Options()
    @State private var result: DocsResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: "Crop", canRun: !sources.isEmpty, run: { await run() }) {
            DocsFileList(sources: $sources)
        } options: {
            Picker("Mode", selection: $options.mode) {
                ForEach(CropOperation.Mode.allCases) { Text($0.title).tag($0) }
            }
            if options.mode == .auto {
                Stepper("Keep \(Int(options.paddingMM)) mm Around Content", value: $options.paddingMM, in: 0...30)
                Toggle("Same Size for All Pages", isOn: $options.sameForAllPages)
            } else {
                Stepper("Top \(Int(options.topMM)) mm", value: $options.topMM, in: 0...150)
                Stepper("Bottom \(Int(options.bottomMM)) mm", value: $options.bottomMM, in: 0...150)
                Stepper("Left \(Int(options.leftMM)) mm", value: $options.leftMM, in: 0...150)
                Stepper("Right \(Int(options.rightMM)) mm", value: $options.rightMM, in: 0...150)
            }
<<<<<<< HEAD
            LabeledContent("Pages") {
                TextField("all", text: $options.pages).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .multilineTextAlignment(.trailing)
            }
=======
            TextField("Pages", text: $options.pages).autocorrectionDisabled().textInputAutocapitalization(.never)
>>>>>>> origin/main
            DocsOutputSection(output: $options.output)
        } result: {
            DocsResultSection(toolID: CropTool.id, result: result, error: error,
                              emptyHint: "Cropping hides the margins; nothing on the page is deleted.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { DocsPresetsMenu(toolID: CropTool.id, options: $options) }
        }
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(CropOperation(sources: sources), options: options, title: DocsRun.title(sources))
    }
}
