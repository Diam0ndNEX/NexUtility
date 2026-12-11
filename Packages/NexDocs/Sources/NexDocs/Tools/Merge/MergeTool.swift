import SwiftUI
import NexCore
import NexUI

/// Documents › Merge PDFs.
public enum MergeTool {
    public static let id = "documents.pdf-merge"
    public static let info = ToolInfo(
        id: id,
        title: "Merge PDFs",
        subtitle: "Combine PDFs and images into one PDF, with bookmarks per file or scanner interleave",
        symbol: "doc.on.doc",
        category: .documents,
        keywords: ["pdf", "merge", "combine", "join", "append", "concatenate", "interleave", "duplex", "bookmarks", "images"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { MergeToolView() } }

    static var presets: [(String, MergeOperation.Options)] {
        var merge = MergeOperation.Options()
        merge.bookmarkPerFile = true
        var interleave = MergeOperation.Options()
        interleave.interleave = true
        interleave.bookmarkPerFile = false
        interleave.output.nameTemplate = "{name} double-sided"
        var byName = MergeOperation.Options()
        byName.order = .name
        return [("Merge with Bookmarks", merge), ("Scanner Interleave", interleave), ("Sort by Name", byName)]
    }
}

struct MergeToolView: View {
    @State private var sources = DocsRun.demoSources()
    @State private var options = MergeOperation.Options()
    @State private var result: DocsResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: options.interleave ? "Interleave" : "Merge", canRun: sources.count >= 2, run: { await run() }) {
            DocsFileList(sources: $sources, allowImages: true, addTitle: "Add PDFs or Images")
            if sources.count == 1 { Text("Add at least one more file.").font(.caption).foregroundStyle(.secondary) }
        } options: {
            Picker("Order", selection: $options.order) {
                ForEach(FileSortOrder.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Bookmark per File", isOn: $options.bookmarkPerFile)
            Toggle("Keep Existing Bookmarks", isOn: $options.keepBookmarks)
            Toggle("Interleave Fronts and Backs", isOn: $options.interleave)
            if options.interleave {
                Toggle("Backs Scanned Last Page First", isOn: $options.reverseBacks)
                Text("First file: front sides. Second file: back sides.").font(.caption).foregroundStyle(.secondary)
            }
            DocsOutputSection(output: $options.output, allowReplace: false)
        } result: {
            DocsResultSection(toolID: MergeTool.id, result: result, error: error,
                              emptyHint: "Add two or more PDFs or images. Drag to reorder.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                DocsPresetsMenu(toolID: MergeTool.id, options: $options, builtIn: MergeTool.presets)
            }
        }
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(MergeOperation(sources: sources), options: options, title: DocsRun.title(sources))
    }
}
