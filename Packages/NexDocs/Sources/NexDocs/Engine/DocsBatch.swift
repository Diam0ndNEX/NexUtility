import Foundation
import PDFKit
import NexCore

/// Runs the same change over many PDFs: open, change, write, deliver (new file or replace the original).
enum DocsBatch {
    struct Change {
        var document: PDFDocument
        var save = PDFSaveOptions()
        var note: String?
        /// Skip saving (for example "nothing changed").
        var skip = false
    }

    /// `keepPassword`: a file that needed a password to open is saved with the same password.
    static func each(_ sources: [PDFSource], output: OutputOptions, keepPassword: Bool = true, context: JobContext,
                     change: (PDFDocument, PDFSource) throws -> Change) throws -> [DocsResultFile] {
        guard !sources.isEmpty else { throw DocsError.nothingToDo("Add a PDF first.") }
        let access = ScopedAccess(sources.map(\.url))
        defer { access.stop() }
        var files: [DocsResultFile] = []
        for (i, source) in sources.enumerated() {
            try context.checkCancellation()
            context.report(Double(i) / Double(sources.count), source.url.lastPathComponent)
            let doc = try PDFLoader.open(source)
            let wasLocked = PDFDocument(url: source.url)?.isLocked ?? false
            var result = try change(doc, source)
            if result.skip { continue }
            if keepPassword, wasLocked, result.save.security == nil, let pw = source.password, !pw.isEmpty {
                var s = PDFSecurity()
                s.openPassword = pw
                result.save.security = s
            }
            let name = NameTemplate.render(output.nameTemplate, name: source.baseName, index: i + 1, count: sources.count, ext: "pdf")
            let temp = try PDFWriter.write(result.document, name: name, in: context.workspace, options: result.save)
            let original = output.destination == .replaceOriginal ? source.url : nil
            let saved = try DocsOutput.deliver(temp, name: name, original: original, options: output, context: context)
            files.append(DocsResultFile(url: saved, pages: result.document.pageCount, note: result.note))
        }
        return files
    }

    /// A fresh copy of `doc` (pages, bookmarks, fields) that carries no encryption.
    static func rebuilt(_ doc: PDFDocument, pages: [Int]? = nil, extraRotation: (Int) -> Int = { _ in 0 }) -> PDFDocument {
        let a = PDFAssembler()
        var map: [Int: Int] = [:]
        for i in pages ?? Array(0..<doc.pageCount) {
            guard let page = doc.page(at: i) else { continue }
            map[i] = a.append(page, extraRotation: extraRotation(i))
        }
        a.copyAttributes(of: doc)
        a.copyOutline(of: doc, pageMap: map)
        return a.finish()
    }
}
