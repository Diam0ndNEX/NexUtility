import SwiftUI
import UniformTypeIdentifiers
import NexCore
import NexUI
#if canImport(UIKit)
import UIKit
#endif

/// Saved codes, searchable, synced through the preset store.
struct QRLibrarySheet: View {
    let onOpen: (QRDocument) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var stores = LibraryStores.shared
    @State private var query = ""

    struct Item: Identifiable { let id: String; let doc: QRDocument }

    private var items: [Item] {
        stores.presets(for: QRTool.id).compactMap { (p: PresetRecord) -> Item? in
            LibraryStores.decodeOptions(QRDocument.self, from: p.optionsJSON).map { Item(id: p.id, doc: $0) }
        }
        .filter { $0.doc.matches(query) }
        .sorted { $0.doc.createdAt > $1.doc.createdAt }
    }

    var body: some View {
        NavigationStack {
            List {
                let list = items
                if list.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "No saved codes" : "No matches",
                                           systemImage: "qrcode",
                                           description: Text(query.isEmpty ? "Tap Save under a code to keep it here." : "Try another word."))
                }
                ForEach(list) { item in
                    Button { onOpen(item.doc); dismiss() } label: { QRLibraryRow(doc: item.doc) }
                        .buttonStyle(.plain)
                        .swipeActions { Button("Delete", role: .destructive) { stores.presets.delete(id: item.id) } }
                        .contextMenu {
                            Button { Clipboard.copy(item.doc.payload) } label: { Label("Copy Content", systemImage: "doc.on.doc") }
                            Button(role: .destructive) { stores.presets.delete(id: item.id) } label: { Label("Delete", systemImage: "trash") }
                        }
                }
            }
            .searchable(text: $query, prompt: "Search saved codes")
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct QRLibraryRow: View {
    let doc: QRDocument
    private var thumbStyle: CodeStyle { var s = doc.style; s.caption = ""; return s }
    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let m = try? CodeGenerator.matrix(for: doc.payload, symbology: doc.style.symbology, correction: doc.style.effectiveCorrection) {
                    CodeImageView(layout: CodeLayout(geometry: CodeGeometry(matrix: m, style: thumbStyle)), logo: doc.style.logoImage)
                } else {
                    Image(systemName: "exclamationmark.triangle")
                }
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(doc.name).font(.body.weight(.medium)).lineLimit(1)
                Text(doc.style.symbology.isLinear ? doc.style.symbology.title : "\(doc.content.type.title) · \(doc.style.symbology.title)")
                    .font(.caption).foregroundStyle(.secondary)
                Text(doc.content.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// Many codes at once: one per line, same look, exported as a folder of PNGs or a printable PDF sheet.
struct QRBatchSheet: View {
    let style: CodeStyle
    let type: QRContentType
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var captionFromLine = true
    @State private var size = 1024.0
    @State private var folder: FolderDocument?
    @State private var pdf: Data?
    @State private var error: String?

    private var lines: [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextInputEditor(text: $text, placeholder: style.symbology.isLinear ? "One value per line" : "One link or text per line",
                                    monospaced: true, minHeight: 160)
                    Text("\(lines.count) codes").font(.caption).foregroundStyle(.secondary)
                } footer: { Text("Uses the current style. Links get https:// added when missing.") }
                Section {
                    Toggle("Print each line under its code", isOn: $captionFromLine)
                    Picker("PNG size", selection: $size) {
                        Text("512 px").tag(512.0); Text("1024 px").tag(1024.0); Text("2048 px").tag(2048.0)
                    }
                }
                Section {
                    Button { makeFolder() } label: { Label("Export PNG Files", systemImage: "folder") }
                    Button { makePDF() } label: { Label("Export Printable PDF Sheet", systemImage: "printer") }
                    if let error { ErrorText(error) }
                }
                .disabled(lines.isEmpty)
            }
            .navigationTitle("Batch Codes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .fileExporter(isPresented: Binding(get: { folder != nil }, set: { if !$0 { folder = nil } }),
                          document: folder, contentType: .folder, defaultFilename: "QR Codes") { r in
                if case .success = r { Haptics.success() }
                folder = nil
            }
            .fileExporter(isPresented: Binding(get: { pdf != nil }, set: { if !$0 { pdf = nil } }),
                          document: pdf.map { BinaryDocument(data: $0) }, contentType: .pdf, defaultFilename: "QR Codes") { r in
                if case .success = r { Haptics.success() }
                pdf = nil
            }
        }
    }

    private func layouts() -> [(name: String, layout: CodeLayout, line: String)] {
        var out: [(name: String, layout: CodeLayout, line: String)] = []
        var failed: [String] = []
        for (i, line) in lines.enumerated() {
            var c = QRContent(type: type == .url ? .url : .text)
            c.text = line
            var s = style
            s.caption = captionFromLine ? line : s.caption
            let doc = QRDocument(name: line, content: c, style: s)
            guard let m = try? CodeGenerator.matrix(for: doc.payload, symbology: s.symbology, correction: s.effectiveCorrection) else {
                failed.append(line); continue
            }
            let slug = String(line.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(40))
            out.append((name: String(format: "%03d-%@.png", i + 1, slug), layout: CodeLayout(geometry: CodeGeometry(matrix: m, style: s)), line: line))
        }
        error = failed.isEmpty ? nil : "Skipped \(failed.count) line(s) that don't fit this code type: \(failed.prefix(3).joined(separator: ", "))"
        return out
    }

    private func makeFolder() {
        var files: [String: FileWrapper] = [:]
        for item in layouts() {
            if let d = CodeExporter.png(item.layout, longSide: size) {
                let w = FileWrapper(regularFileWithContents: d)
                w.preferredFilename = item.name
                files[item.name] = w
            }
        }
        guard !files.isEmpty else { Haptics.error(); return }
        folder = FolderDocument(files: files)
    }

    private func makePDF() {
        #if canImport(UIKit)
        let items = layouts()
        guard !items.isEmpty else { Haptics.error(); return }
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)   // A4 in points
        let cols = 3, rows = 4, margin: CGFloat = 36
        let cellW = (page.width - margin * 2) / CGFloat(cols), cellH = (page.height - margin * 2) / CGFloat(rows)
        let images: [CGImage] = items.compactMap { CodeExporter.cgImage($0.layout, longSide: 600) }
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            for (i, img) in images.enumerated() {
                if i % (cols * rows) == 0 { ctx.beginPage() }
                let k = i % (cols * rows)
                let cell = CGRect(x: margin + CGFloat(k % cols) * cellW, y: margin + CGFloat(k / cols) * cellH, width: cellW, height: cellH)
                let box = cell.insetBy(dx: 10, dy: 10)
                let aspect = CGFloat(img.width) / CGFloat(img.height)
                var r = CGRect(x: 0, y: 0, width: box.width, height: box.width / aspect)
                if r.height > box.height { r = CGRect(x: 0, y: 0, width: box.height * aspect, height: box.height) }
                r.origin = CGPoint(x: box.midX - r.width / 2, y: box.midY - r.height / 2)
                UIImage(cgImage: img).draw(in: r)
            }
        }
        pdf = data
        #endif
    }
}

/// A folder of files for the Files exporter.
struct FolderDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.folder] }
    var files: [String: FileWrapper]
    init(files: [String: FileWrapper]) { self.files = files }
    init(configuration: ReadConfiguration) throws { files = configuration.file.fileWrappers ?? [:] }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(directoryWithFileWrappers: files) }
}
