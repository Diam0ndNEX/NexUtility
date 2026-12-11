import Foundation
import PDFKit
import NexCore

/// Adds, changes or removes a PDF's password and restrictions.
public struct PasswordOperation: ToolOperation {
    public enum Mode: String, Codable, Sendable, CaseIterable, Identifiable {
        case add, remove
        public var id: String { rawValue }
        public var title: String { self == .add ? "Add or Change" : "Remove" }
    }

    public struct Options: Codable, Sendable, Equatable {
        public var mode: Mode = .add
        public var security = PDFSecurity()
        public var output = OutputOptions(nameTemplate: "{name} protected")
        public init() {}
    }

    public let sources: [PDFSource]
    public var toolID: String { PasswordTool.id }
    public init(sources: [PDFSource]) { self.sources = sources }

    public func run(options: Options, context: JobContext) async throws -> DocsResult {
        if options.mode == .add, !options.security.isActive {
            throw DocsError.nothingToDo("Type a password to open the file, a password for the restrictions, or both.")
        }
        let files = try DocsBatch.each(sources, output: options.output, keepPassword: false, context: context) { doc, source in
            if options.mode == .remove {
                if !doc.isEncrypted {
                    return DocsBatch.Change(document: doc, note: "Was not protected", skip: true)
                }
                if !(doc.allowsDocumentChanges && doc.allowsCopying), source.password?.isEmpty ?? true {
                    throw DocsError.needsPassword(source.url.lastPathComponent)
                }
                return DocsBatch.Change(document: DocsBatch.rebuilt(doc))
            }
            var save = PDFSaveOptions()
            save.security = options.security
            return DocsBatch.Change(document: DocsBatch.rebuilt(doc), save: save)
        }
        if files.isEmpty, options.mode == .remove {
            throw DocsError.nothingToDo("None of these PDFs has a password.")
        }
        let verb = options.mode == .add ? "Protected" : "Removed the password from"
        return DocsResult(files: files, summary: "\(verb) \(files.count.counted("file"))")
    }
}
