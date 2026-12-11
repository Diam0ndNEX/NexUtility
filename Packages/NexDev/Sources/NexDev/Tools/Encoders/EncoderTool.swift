import SwiftUI
import UniformTypeIdentifiers
import NexCore
import NexUI

/// Developer › Encode and Decode: Base64 and friends, live, with auto-detect and file mode for Base64.
public enum EncoderTool {
    public static let id = "developer.encode"
    public static let info = ToolInfo(
        id: id, title: "Encode and Decode",
        subtitle: "Base64, Base32, hex, URL, HTML entities, Unicode, Punycode, Morse and more",
        symbol: "arrow.left.arrow.right.square", category: .developer,
        keywords: ["base64", "base64url", "base32", "hex", "url encode", "url decode", "percent", "html entities",
                   "escape", "unescape", "unicode", "quoted printable", "punycode", "idn", "rot13", "binary", "octal",
                   "morse", "data uri", "decoder", "encoder"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { EncoderView() } }
}

struct EncoderView: View {
    enum Direction: String, CaseIterable, Identifiable { case encode = "Encode", decode = "Decode"; var id: String { rawValue } }
    enum Source: String, CaseIterable, Identifiable { case text = "Text", file = "File"; var id: String { rawValue } }

    @AppStorage("dev.encode.codec") private var codec: Codec = .base64
    @AppStorage("dev.encode.direction") private var direction: Direction = .encode
    @AppStorage("dev.encode.charset") private var charset: TextCharset = .utf8
    @AppStorage("dev.encode.wrap") private var wrap = 0
    @State private var source: Source = .text
    @State private var input = DemoMode.isActive ? "Grüße aus Wien! 👋 https://example.com/?q=a b" : ""
    @State private var output = ""
    @State private var error: String?
    @State private var fileURL: URL?
    @State private var decodedFile: DecodedFile?
    @State private var exportFile = false
    @State private var importing = false
    @State private var dataURI = true

    var body: some View {
        ToolScreen {
            Picker("Direction", selection: $direction) {
                ForEach(Direction.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if codec == .base64 || codec == .base64url {
                Picker("Source", selection: $source) { ForEach(Source.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
            }
            if source == .file && direction == .encode && (codec == .base64 || codec == .base64url) {
                Button { importing = true } label: { Label(fileURL?.lastPathComponent ?? "Choose File", systemImage: "doc") }
                Toggle("As data: URI", isOn: $dataURI).onChange(of: dataURI) { if let fileURL { encodeFile(fileURL) } }
                Text("Files up to 20 MB.").font(.caption).foregroundStyle(.secondary)
            } else {
                TextInputEditor(text: $input, placeholder: direction == .encode ? "Text to encode" : "Text to decode")
                let guesses = Codec.detect(input).filter { $0 != codec }
                if direction == .decode, let g = guesses.first {
                    Button { codec = g } label: { Label("Looks like \(g.title). Switch?", systemImage: "wand.and.stars") }
                        .font(.callout).buttonStyle(.borderless)
                }
                if input.split(separator: ".").count == 3, input.hasPrefix("eyJ") {
                    Label("This looks like a JWT. Open JWT Decoder to see its claims.", systemImage: "key")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        } options: {
            Picker("Format", selection: $codec) {
                ForEach(Codec.allCases) { Text($0.title).tag($0) }
            }
            if codec.usesBytes {
                Picker("Character set", selection: $charset) { ForEach(TextCharset.allCases) { Text($0.title).tag($0) } }
            }
            if codec.supportsWrap && direction == .encode {
                Picker("Line wrap", selection: $wrap) {
                    Text("None").tag(0); Text("64 (PEM)").tag(64); Text("76 (MIME)").tag(76)
                }
            }
            Button { swap() } label: { Label("Swap Input and Output", systemImage: "arrow.up.arrow.down") }
                .disabled(output.isEmpty)
        } result: {
            if let error { ErrorText(error) }
            if let decodedFile {
                LabeledContent("Decoded bytes", value: ByteFormat.string(Int64(decodedFile.data.count)))
                LabeledContent("Detected type", value: decodedFile.typeName)
                Button { exportFile = true } label: { Label("Save as File", systemImage: "square.and.arrow.down") }
            }
            if !output.isEmpty {
                OutputTextView(text: output, onUseAsInput: { swap() })
            } else if error == nil && decodedFile == nil {
                HintText(direction == .encode ? "The encoded text appears here as you type." : "The decoded text appears here as you type.")
            }
        }
        .onChange(of: input, initial: true) { recompute() }
        .onChange(of: codec) { recompute() }
        .onChange(of: direction) { recompute() }
        .onChange(of: charset) { recompute() }
        .onChange(of: wrap) { recompute() }
        .onChange(of: source) { output = ""; error = nil; if source == .text { recompute() } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { fileURL = url; encodeFile(url) }
        }
        .fileExporter(isPresented: $exportFile, document: decodedFile.map { BinaryDocument(data: $0.data) },
                      contentType: decodedFile?.type ?? .data, defaultFilename: "Decoded.\(decodedFile?.ext ?? "bin")") { _ in }
    }

    private func swap() {
        guard !output.isEmpty else { return }
        input = output
        direction = direction == .encode ? .decode : .encode
        source = .text
    }

    private func recompute() {
        decodedFile = nil
        guard source == .text || !(codec == .base64 || codec == .base64url) else { return }
        guard !input.isEmpty else { output = ""; error = nil; return }
        do {
            if direction == .encode {
                output = try codec.encode(input, charset: charset, wrap: wrap)
            } else {
                do {
                    output = try codec.decode(input, charset: charset)
                } catch _ where codec.usesBytes {
                    // Not text: offer the bytes as a file instead (images in Base64, for example).
                    let data = try codec.decodeBytes(input)
                    decodedFile = DecodedFile(data: data)
                    output = ""
                }
            }
            error = nil
        } catch {
            output = ""
            self.error = error.localizedDescription
        }
    }

    private func encodeFile(_ url: URL) {
        do {
            let data: Data = try SecurityScoped.access(url) {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size > TextFileLoader.maxBytes { throw CodecError("Choose a file up to 20 MB.") }
                return try Data(contentsOf: url)
            }
            let b64 = codec == .base64url ? Codecs.base64URL(data) : data.base64EncodedString()
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            if dataURI { output = "data:\(type);base64,\(b64)" }
            else { output = wrap > 0 && codec == .base64 ? Codecs.wrap(b64, every: wrap) : b64 }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct DecodedFile: Equatable {
    let data: Data
    var type: UTType { FileSignature.type(of: data) }
    var ext: String { type.preferredFilenameExtension ?? "bin" }
    var typeName: String { type.localizedDescription ?? ext.uppercased() }
}

/// Recognises common file types from their first bytes.
enum FileSignature {
    static func type(of data: Data) -> UTType {
        let b = [UInt8](data.prefix(12))
        func starts(_ sig: [UInt8]) -> Bool { b.count >= sig.count && Array(b.prefix(sig.count)) == sig }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return .png }
        if starts([0xFF, 0xD8, 0xFF]) { return .jpeg }
        if starts([0x47, 0x49, 0x46, 0x38]) { return .gif }
        if starts([0x25, 0x50, 0x44, 0x46]) { return .pdf }
        if starts([0x50, 0x4B, 0x03, 0x04]) { return .zip }
        if starts([0x1F, 0x8B]) { return .gzip }
        if b.count >= 12, starts([0x52, 0x49, 0x46, 0x46]), Array(b[8..<12]) == [0x57, 0x45, 0x42, 0x50] { return .webP }
        if b.count >= 12, Array(b[4..<8]) == [0x66, 0x74, 0x79, 0x70] {
            let brand = String(decoding: b[8..<12], as: UTF8.self)
            if brand.hasPrefix("hei") || brand.hasPrefix("mif") { return .heic }
            return .mpeg4Movie
        }
        if starts([0x49, 0x44, 0x33]) || starts([0xFF, 0xFB]) { return .mp3 }
        if starts([0x3C, 0x3F, 0x78, 0x6D, 0x6C]) { return .xml }
        if starts([0x3C, 0x73, 0x76, 0x67]) { return .svg }
        return .data
    }
}

struct BinaryDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
