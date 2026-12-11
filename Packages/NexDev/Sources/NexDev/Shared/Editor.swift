import SwiftUI
import UniformTypeIdentifiers
import NexCore
import NexUI

/// The shared text input every text and developer tool uses: a monospaced editor with Paste, Clear
/// and Open (plain text files from Files). Tools add their own options and result panels around it.
struct TextInputEditor: View {
    @Binding var text: String
    var placeholder: String = "Type or paste text"
    var monospaced: Bool = true
    var minHeight: CGFloat = 140
    var allowsOpen: Bool = true
    @State private var importing = false
    @State private var openError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(monospaced ? .callout.monospaced() : .body)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: minHeight)
                    .accessibilityLabel(placeholder)
                if text.isEmpty {
                    Text(placeholder)
                        .font(monospaced ? .callout.monospaced() : .body)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8).padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            HStack(spacing: 16) {
                Button { if let s = Clipboard.string { text = s; Haptics.tap() } } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                if allowsOpen {
                    Button { importing = true } label: { Label("Open", systemImage: "folder") }
                }
                Spacer()
                if !text.isEmpty {
                    Text("\(text.count) chars").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Button(role: .destructive) { text = "" } label: { Label("Clear", systemImage: "xmark.circle") }
                        .labelStyle(.iconOnly)
                }
            }
            .buttonStyle(.borderless)
            .font(.subheadline)
            if let openError { ErrorText(openError) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text, .json, .xml, .commaSeparatedText, .sourceCode, .data],
                      allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            do {
                text = try TextFileLoader.load(url)
                openError = nil
            } catch {
                openError = error.localizedDescription
            }
        }
    }
}

enum TextFileLoader {
    /// Largest file the text tools open into the editor.
    static let maxBytes = 20 * 1024 * 1024

    static func load(_ url: URL) throws -> String {
        try SecurityScoped.access(url) {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > maxBytes { throw JobFailure("That file is \(ByteFormat.string(Int64(size))). The editor opens text files up to 20 MB.") }
            let data = try Data(contentsOf: url)
            if let s = String(data: data, encoding: .utf8) { return s }
            if let s = String(data: data, encoding: .utf16) { return s }
            if let s = String(data: data, encoding: .isoLatin1) { return s }
            throw JobFailure("This file isn't readable as text.")
        }
    }
}

/// Shows a tool's text output with Copy, Share and Save, selectable and monospaced.
struct OutputTextView: View {
    let text: String
    var monospaced: Bool = true
    var fileName: String = "Result.txt"
    var onUseAsInput: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.vertical) {
                Text(text.isEmpty ? " " : text)
                    .font(monospaced ? .callout.monospaced() : .body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 60, maxHeight: 420)
            HStack(spacing: 16) {
                CopyButton(text)
                ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") }
                    .disabled(text.isEmpty)
                SaveTextButton(text: text, fileName: fileName)
                if let onUseAsInput {
                    Spacer()
                    Button { onUseAsInput() } label: { Label("Use as Input", systemImage: "arrow.uturn.up") }
                        .disabled(text.isEmpty)
                }
            }
            .buttonStyle(.borderless)
            .font(.subheadline)
        }
    }
}

/// Saves text to Files through the system exporter.
struct SaveTextButton: View {
    let text: String
    var fileName: String = "Result.txt"
    var contentType: UTType = .plainText
    @State private var exporting = false

    var body: some View {
        Button { exporting = true } label: { Label("Save", systemImage: "square.and.arrow.down") }
            .disabled(text.isEmpty)
            .fileExporter(isPresented: $exporting, document: PlainTextDocument(text: text, type: contentType),
                          contentType: contentType, defaultFilename: fileName) { _ in }
    }
}

struct PlainTextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    static var writableContentTypes: [UTType] { [.plainText, .json, .xml, .commaSeparatedText, .yaml, .propertyList, .html, .svg, .data] }
    var text: String
    var type: UTType = .plainText
    init(text: String, type: UTType = .plainText) { self.text = text; self.type = type }
    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// Small rounded stat tile (label over a big number).
struct StatTile: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Grid of stat tiles that fits two columns on iPhone and more on iPad.
struct StatGrid: View {
    let items: [(String, String)]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in StatTile(label: item.0, value: item.1) }
        }
    }
}

/// Placeholder line shown in a result area before there is anything to show.
struct HintText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).foregroundStyle(.secondary).font(.callout) }
}
