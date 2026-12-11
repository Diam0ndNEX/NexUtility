import SwiftUI
import NexCore
import NexUI

/// Documents › Searchable PDF (OCR).
public enum OCRTool {
    public static let id = "documents.pdf-ocr"
    public static let info = ToolInfo(
        id: id,
<<<<<<< HEAD
        title: "Searchable PDF",
=======
        title: "Searchable PDF (OCR)",
>>>>>>> origin/main
        subtitle: "Recognize text in scans and photos: searchable PDF, plain text, Markdown or tables as CSV",
        symbol: "text.viewfinder",
        category: .documents,
        keywords: ["ocr", "text recognition", "searchable", "scan", "scanned", "pdf", "copy text", "markdown", "table", "csv",
                   "photo to text", "image to text", "vision"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { OCRToolView() } }

    static var presets: [(String, OCROperation.Options)] {
        let pdf = OCROperation.Options()
        var text = OCROperation.Options()
        text.searchablePDF = false; text.plainText = true
        var tables = OCROperation.Options()
        tables.searchablePDF = false; tables.markdown = true; tables.tablesCSV = true
        var fast = OCROperation.Options()
        fast.settings.accuracy = .fast
        return [("Searchable PDF", pdf), ("Text Only", text), ("Markdown and Tables", tables), ("Fast Draft", fast)]
    }
}

struct OCRToolView: View {
    @State private var sources = DocsRun.demoSources(1)
    @State private var options = OCROperation.Options()
    @State private var result: DocsResult?
    @State private var error: String?
    @State private var languages: [String] = []

    var body: some View {
        ToolScreen(runTitle: "Recognize Text", canRun: !sources.isEmpty, run: { await run() }) {
            DocsFileList(sources: $sources, allowImages: true, addTitle: "Add Scans or Photos")
            if sources.contains(where: { ImageLoader.isImage($0.url) }) {
                Text("Photos are combined into one PDF, in this order.").font(.caption).foregroundStyle(.secondary)
            }
        } options: {
            Picker("Accuracy", selection: $options.settings.accuracy) {
                ForEach(OCRSettings.Accuracy.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Menu {
                Button { options.settings.languages = [] } label: {
                    if options.settings.languages.isEmpty { Label("Detect Automatically", systemImage: "checkmark") } else { Text("Detect Automatically") }
                }
                Divider()
                ForEach(languages, id: \.self) { id in
                    Button { toggle(id) } label: {
                        if options.settings.languages.contains(id) {
                            Label(OCREngine.displayName(id), systemImage: "checkmark")
                        } else {
                            Text(OCREngine.displayName(id))
                        }
                    }
                }
            } label: {
                LabeledContent("Languages", value: languageSummary)
            }
            Toggle("Language Correction", isOn: $options.settings.languageCorrection)
            Toggle("Skip Pages That Have Text", isOn: $options.skipPagesWithText)
            Text("Save").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Toggle("Searchable PDF", isOn: $options.searchablePDF)
            Toggle("Plain Text (.txt)", isOn: $options.plainText)
            Toggle("Markdown (.md)", isOn: $options.markdown)
            Toggle("Tables as CSV", isOn: $options.tablesCSV)
            DocsOutputSection(output: $options.output)
        } result: {
            DocsResultSection(toolID: OCRTool.id, result: result, error: error,
                              emptyHint: "Add scanned PDFs or photos of documents. Everything stays on this device.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .task { if languages.isEmpty { languages = OCREngine.supportedLanguages() } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                DocsPresetsMenu(toolID: OCRTool.id, options: $options, builtIn: OCRTool.presets)
            }
        }
    }

    private var languageSummary: String {
        let l = options.settings.languages
        if l.isEmpty { return "Automatic" }
        if l.count == 1 { return OCREngine.displayName(l[0]) }
        return "\(l.count) languages"
    }

    private func toggle(_ id: String) {
        if let i = options.settings.languages.firstIndex(of: id) {
            options.settings.languages.remove(at: i)
        } else {
            options.settings.languages.append(id)
        }
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(OCROperation(sources: sources), options: options,
                                            title: DocsRun.title(sources), long: true)
    }
}
