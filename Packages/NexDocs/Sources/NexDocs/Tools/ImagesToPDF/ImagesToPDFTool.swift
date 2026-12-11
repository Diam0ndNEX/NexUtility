import SwiftUI
import PhotosUI
import NexCore
import NexUI

/// Documents › Images to PDF.
public enum ImagesToPDFTool {
    public static let id = "documents.images-to-pdf"
    public static let info = ToolInfo(
        id: id,
        title: "Images to PDF",
        subtitle: "Turn photos and images into a PDF: page size, margins, grids and captions",
        symbol: "photo.stack",
        category: .documents,
        keywords: ["images", "photos", "pictures", "jpg", "jpeg", "png", "heic", "webp", "to pdf", "convert", "combine",
                   "contact sheet", "grid", "scan"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ImagesToPDFToolView() } }

    static var presets: [(String, ImagesToPDFOperation.Options)] {
        let a4 = ImagesToPDFOperation.Options()
        var full = ImagesToPDFOperation.Options()
        full.pageSize = .fitImage; full.marginMM = 0
        var sheet = ImagesToPDFOperation.Options()
        sheet.perPage = 9; sheet.captions = true; sheet.scaling = .fill
        var docs = ImagesToPDFOperation.Options()
        docs.marginMM = 0; docs.scaling = .fit; docs.quality = 0.7
        return [("Standard Pages", a4), ("Full Bleed (fit to image)", full), ("Contact Sheet (3 × 3)", sheet), ("Document Photos", docs)]
    }
}

struct ImagesToPDFToolView: View {
    @State private var sources: [PDFSource] = []
    @State private var options = ImagesToPDFOperation.Options()
    @State private var result: DocsResult?
    @State private var error: String?
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var color = Color.white

    var body: some View {
        ToolScreen(runTitle: "Make PDF", canRun: !sources.isEmpty, run: { await run() }) {
            DocsFileList(sources: $sources, allowPDFs: false, allowImages: true, addTitle: "Add Images")
            PhotosPicker(selection: $photoItems, matching: .images, photoLibrary: .shared()) {
                Label(importing ? "Adding Photos…" : "Add from Photos", systemImage: "photo.on.rectangle")
            }
            .disabled(importing)
        } options: {
            Picker("Page Size", selection: $options.pageSize) {
                ForEach(ImagesToPDFOperation.PageSizeChoice.allCases) { Text($0.title).tag($0) }
            }
            if options.pageSize == .custom {
                Stepper("Width \(Int(options.customWidthMM)) mm", value: $options.customWidthMM, in: 20...1000, step: 5)
                Stepper("Height \(Int(options.customHeightMM)) mm", value: $options.customHeightMM, in: 20...1000, step: 5)
            }
            if options.pageSize != .fitImage {
                Picker("Orientation", selection: $options.orientation) {
                    ForEach(ImagesToPDFOperation.Orientation.allCases) { Text($0.title).tag($0) }
                }
            }
            Picker("Images per Page", selection: $options.perPage) {
                ForEach([1, 2, 4, 6, 9], id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Scaling", selection: $options.scaling) {
                ForEach(ImagesToPDFOperation.Scaling.allCases) { Text($0.title).tag($0) }
            }
            Stepper("Margin \(Int(options.marginMM)) mm", value: $options.marginMM, in: 0...50)
            ColorPicker("Background", selection: $color, supportsOpacity: false)
            LabeledContent("Image Quality \(Int(options.quality * 100))%") {
                Slider(value: $options.quality, in: 0.3...1, step: 0.05)
            }
            Picker("Order", selection: $options.sort) {
                ForEach(ImagesToPDFOperation.Sort.allCases) { Text($0.title).tag($0) }
            }
            Toggle("File Name Captions", isOn: $options.captions)
            DocsOutputSection(output: $options.output, allowReplace: false)
        } result: {
            DocsResultSection(toolID: ImagesToPDFTool.id, result: result, error: error,
                              emptyHint: "Add photos or images (HEIC, JPEG, PNG, WebP, RAW…). Drag to reorder.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .onChange(of: color) { _, c in options.backgroundHex = Self.hex(c) }
        .onChange(of: photoItems) { _, items in Task { await importPhotos(items) } }
        .task {
            if DemoMode.isActive, sources.isEmpty { sources = DocsDemoImages.make().map { PDFSource(url: $0) } }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                DocsPresetsMenu(toolID: ImagesToPDFTool.id, options: $options, builtIn: ImagesToPDFTool.presets)
            }
        }
    }

    /// Copies picked photos into the job's temp area so they can be read like files.
    private func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        importing = true
        defer { importing = false; photoItems = [] }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhotosImport", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (i, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let url = NexPaths.uniqueURL(in: folder, fileName: "Photo \(i + 1).\(ext)")
            if (try? data.write(to: url)) != nil { sources.append(PDFSource(url: url)) }
        }
    }

    static func hex(_ color: Color) -> String {
        let r = color.resolve(in: EnvironmentValues())
        func c(_ v: Float) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r.red), c(r.green), c(r.blue))
    }

    private func run() async {
        result = nil
        let op = ImagesToPDFOperation(images: sources.map(\.url))
        (result, error) = await DocsRun.run(op, options: options, title: "\(sources.count.counted("image"))", long: sources.count > 20)
    }
}

/// Three small demo pictures for the UI tour.
enum DocsDemoImages {
    static func make() -> [URL] {
        let folder = NexPaths.documents.appendingPathComponent("Sample", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (1...3).compactMap { n in
            let url = folder.appendingPathComponent("Photo \(n).jpg")
            if !FileManager.default.fileExists(atPath: url.path),
               let image = SampleDocs.noisyImage(width: 600, height: n == 2 ? 400 : 800, seed: n),
               let data = ImageEncoder.data(image, format: .jpeg, quality: 0.8) {
                try? data.write(to: url)
            }
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }
}
