import SwiftUI
import NexCore
import NexUI

/// Documents › Split PDF.
public enum SplitTool {
    public static let id = "documents.pdf-split"
    public static let info = ToolInfo(
        id: id,
        title: "Split PDF",
        subtitle: "Cut PDFs by page count, ranges, bookmarks, file size or into single pages",
        symbol: "scissors",
        category: .documents,
        keywords: ["pdf", "split", "cut", "separate", "divide", "burst", "pages", "ranges", "chapters", "size limit", "email"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { SplitToolView() } }

    static var presets: [(String, SplitOperation.Options)] {
        var single = SplitOperation.Options()
        single.rule = .singlePages
        var chapters = SplitOperation.Options()
        chapters.rule = .bookmarks
        var mail = SplitOperation.Options()
        mail.rule = .maxSize
        mail.maxSizeMB = 10
        return [("Split to Single Pages", single), ("Split by Chapters", chapters), ("Email Size (10 MB)", mail)]
    }
}

struct SplitToolView: View {
    @State private var sources = DocsRun.demoSources(0)
    @State private var options = SplitOperation.Options()
    @State private var result: DocsResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: "Split", canRun: !sources.isEmpty, run: { await run() }) {
            DocsFileList(sources: $sources)
            if sources.count > 1 { Text("Every PDF is split with the same rule.").font(.caption).foregroundStyle(.secondary) }
        } options: {
            Picker("Split", selection: $options.rule) {
                ForEach(SplitRule.allCases) { Text($0.title).tag($0) }
            }
            switch options.rule {
            case .everyN:
                Stepper("Every \(options.everyN.counted("page"))", value: $options.everyN, in: 1...500)
            case .ranges:
                VStack(alignment: .leading, spacing: 4) {
<<<<<<< HEAD
                    LabeledContent("Ranges") {
                        TextField("1-3, 4-end", text: $options.ranges)
                            .multilineTextAlignment(.trailing)
                    }
=======
                    TextField("Ranges", text: $options.ranges)
>>>>>>> origin/main
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Text("One file per part, for example 1-3, 4-10, 11-end").font(.caption).foregroundStyle(.secondary)
                }
            case .bookmarks:
                Text("A new file starts at every top-level bookmark.").font(.caption).foregroundStyle(.secondary)
            case .maxSize:
                Stepper(String(format: "At most %.1f MB per file", options.maxSizeMB), value: $options.maxSizeMB, in: 0.5...500, step: 0.5)
            case .singlePages:
                Text("Every page becomes its own PDF.").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Keep Bookmarks", isOn: $options.keepBookmarks)
            DocsOutputSection(output: $options.output, allowReplace: false, tokens: "{name} {n} {start} {end}")
        } result: {
            DocsResultSection(toolID: SplitTool.id, result: result, error: error, emptyHint: "Add a PDF and choose how to split it.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                DocsPresetsMenu(toolID: SplitTool.id, options: $options, builtIn: SplitTool.presets)
            }
        }
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(SplitOperation(sources: sources), options: options, title: DocsRun.title(sources))
    }
}
