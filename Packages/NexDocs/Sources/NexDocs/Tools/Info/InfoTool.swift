import SwiftUI
import NexCore
import NexUI

/// Documents › PDF Info and Metadata.
public enum InfoTool {
    public static let id = "documents.pdf-info"
    public static let info = ToolInfo(
        id: id,
        title: "PDF Info and Metadata",
        subtitle: "Pages, sizes, security, text and scans; edit or remove title, author and keywords",
        symbol: "info.circle",
        category: .documents,
        keywords: ["pdf", "info", "properties", "metadata", "title", "author", "subject", "keywords", "producer", "version",
                   "page size", "strip", "remove metadata", "privacy"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { InfoToolView() } }
}

struct InfoToolView: View {
    @State private var sources = DocsRun.demoSources(0)
    @State private var options = MetadataOperation.Options()
    @State private var report: PDFReport?
    @State private var reportError: String?
    @State private var result: DocsResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: options.stripAll ? "Remove Metadata" : "Save Metadata", canRun: !sources.isEmpty, run: { await run() }) {
            DocsFileList(sources: $sources)
            if let reportError { ErrorText(reportError) }
            if let report { reportView(report) }
        } options: {
            Toggle("Remove All Metadata", isOn: $options.stripAll)
            if !options.stripAll {
                TextField("Title", text: $options.metadata.title)
                TextField("Author", text: $options.metadata.author)
                TextField("Subject", text: $options.metadata.subject)
                TextField("Keywords (comma separated)", text: $options.metadata.keywords)
                TextField("Creator", text: $options.metadata.creator)
                if sources.count > 1 {
                    Toggle("Only Write Filled-In Fields", isOn: $options.onlyFilled)
                }
            }
            DocsOutputSection(output: $options.output)
        } result: {
            DocsResultSection(toolID: InfoTool.id, result: result, error: error, emptyHint: "Edit the fields, then save.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .task(id: sources.first) { await load() }
    }

    @ViewBuilder private func reportView(_ r: PDFReport) -> some View {
        Group {
            LabeledContent("Pages", value: "\(r.pages)")
            LabeledContent("File Size", value: ByteFormat.string(r.bytes))
            LabeledContent("Page Size", value: r.pageSizes.joined(separator: ", "))
            LabeledContent("PDF Version", value: r.version)
            LabeledContent("Text", value: r.textPages == 0 ? "None (not searchable)" : "\(r.textPages.counted("page")), \(r.characters) characters")
            if r.scannedPages > 0 { LabeledContent("Scanned Pages", value: "\(r.scannedPages)") }
            LabeledContent("Bookmarks", value: "\(r.bookmarks)")
            LabeledContent("Annotations", value: r.formFields > 0 ? "\(r.annotations) (\(r.formFields) form fields)" : "\(r.annotations)")
            LabeledContent("Security", value: securityText(r))
            if !r.producer.isEmpty { LabeledContent("Producer", value: r.producer) }
            if let d = r.created { LabeledContent("Created", value: d.formatted(date: .abbreviated, time: .shortened)) }
            if let d = r.modified { LabeledContent("Modified", value: d.formatted(date: .abbreviated, time: .shortened)) }
        }
        .font(.callout)
        .textSelection(.enabled)
    }

    private func securityText(_ r: PDFReport) -> String {
        guard r.encrypted else { return "Not protected" }
        var parts = [r.locked ? "Password to open" : "Restrictions only"]
        if !r.allowsPrinting { parts.append("no printing") }
        if !r.allowsCopying { parts.append("no copying") }
        if !r.allowsChanges { parts.append("no editing") }
        return parts.joined(separator: ", ")
    }

    private func load() async {
        report = nil
        reportError = nil
        guard let source = sources.first else { return }
        let r = await Task.detached(priority: .userInitiated) { () -> Result<PDFReport, Error> in
            let access = ScopedAccess([source.url])
            defer { access.stop() }
            return Result { try PDFReport.read(source) }
        }.value
        switch r {
        case .success(let rep):
            report = rep
            if sources.count == 1 { options.metadata = rep.metadata }
        case .failure(let e):
            reportError = e.localizedDescription
        }
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(MetadataOperation(sources: sources), options: options, title: DocsRun.title(sources))
    }
}
