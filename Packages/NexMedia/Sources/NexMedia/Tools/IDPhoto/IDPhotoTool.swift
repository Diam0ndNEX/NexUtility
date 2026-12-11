import SwiftUI
import CoreImage
import NexCore
import NexUI

/// Media › ID Photo Maker.
public enum IDPhotoTool {
    public static let id = "media.id-photo"
    public static let info = ToolInfo(
        id: id,
        title: "ID Photo Maker",
        subtitle: "Passport and ID photos to official sizes: background swap, rule check, print sheet",
        symbol: "person.crop.square.badge.camera",
        category: .media,
        keywords: ["passport", "id photo", "visa", "biometric", "35x45", "2x2", "driving licence", "license", "print sheet",
                   "background", "white background", "pass photo", "reisepass", "ausweis"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { IDPhotoView() } }
}

public struct IDPhotoOutput: Sendable {
    public var results: [ImageResult]
    public var rules: [IDRuleResult]
}

/// Saves the photo (JPG at the print resolution) and the print sheet (JPG and PDF).
public struct IDPhotoOperation: ToolOperation {
    public let item: ImageItem
    public let outputFolder: URL?
    public var toolID: String { IDPhotoTool.id }
    public init(item: ImageItem, outputFolder: URL? = nil) { self.item = item; self.outputFolder = outputFolder }

    public func run(options: IDPhotoEngine.Options, context: JobContext) async throws -> IDPhotoOutput {
        context.report(0.1, "Finding the face")
        let image = try item.load(maxPixel: 4096)
        let (face, mask) = try IDPhotoEngine.analyze(image)
        try context.checkCancellation()
        context.report(0.4, "Cutting out and placing")
        let photo = try IDPhotoEngine.render(image, face: face, mask: mask, options: options)
        let rules = IDPhotoEngine.check(face: face, mask: mask, image: image, options: options)
        let s = IDPhotoStandards.standard(id: options.standardID)
        let folder = outputFolder ?? MediaOutput.folder("ID Photos")
        var results: [ImageResult] = []
        func save(_ data: Data, name: String, size: (Int, Int)) throws {
            let temp = context.workspace.appendingPathComponent(UUID().uuidString)
            try data.write(to: temp)
            let out = try MediaOutput.withAccess(folder) { try context.commit(temp, to: folder, name: name) }
            results.append(ImageResult(sourceName: item.displayName, output: out, inputBytes: 0, outputBytes: Int64(data.count),
                                       width: size.0, height: size.1))
        }
        let base = "\(item.displayName) \(s.id.uppercased()) \(IDPhotoStandard.mm(s.widthMM))x\(IDPhotoStandard.mm(s.heightMM))"
        try save(try ImageIOKit.encode(photo, as: .jpeg, options: .init(quality: 0.95, dpi: options.dpi)), name: "\(base).jpg",
                 size: (photo.width, photo.height))
        context.report(0.75, "Laying out the print sheet")
        if let sheet = try IDPhotoEngine.sheet(photo, standard: s, sheet: options.sheet, dpi: options.dpi) {
            try save(try ImageIOKit.encode(sheet, as: .jpeg, options: .init(quality: 0.95, dpi: options.dpi)),
                     name: "\(base) sheet.jpg", size: (sheet.width, sheet.height))
            try save(try ImageIOKit.pdfData([sheet], dpi: options.dpi), name: "\(base) sheet.pdf", size: (sheet.width, sheet.height))
        }
        return IDPhotoOutput(results: results, rules: rules)
    }
}

struct IDPhotoView: View {
    @State private var urls: [URL] = []
    @State private var options = IDPhotoEngine.Options()
    @State private var analysis: (FaceGeometry, CIImage?, CGImage)?
    @State private var preview: UIImage?
    @State private var rules: [IDRuleResult] = []
    @State private var analyzing = false
    @State private var showCamera = false
    @State private var results: [ImageResult] = []
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: "Save Photo and Print Sheet", canRun: analysis != nil, run: { await run() }) {
            ImagePickerBar(urls: $urls, multiple: false, kinds: [.images]) { results = [] }
            if CameraPicker.isAvailable {
                Button { showCamera = true } label: { Label("Take Photo", systemImage: "camera") }
            }
            if urls.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tips for a good ID photo").font(.subheadline.weight(.semibold))
                    Text("• Stand in front of a plain wall in soft, even light.\n• Look straight at the camera with a neutral face, eyes open.\n• Leave space above your head and include your shoulders.\n• Have someone take it from about 1.5 m away, at eye level.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        } options: {
            Picker("Standard", selection: $options.standardID) {
                ForEach(IDPhotoStandards.all) { Text($0.name).tag($0.id) }
            }
            let s = IDPhotoStandards.standard(id: options.standardID)
            Text("\(s.sizeText) · head \(IDPhotoStandard.mm(s.headMinMM))–\(IDPhotoStandard.mm(s.headMaxMM)) mm. \(s.note)")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Background", selection: $options.background) { ForEach(IDBackground.allCases) { Text($0.title).tag($0) } }
            Toggle("Light enhance", isOn: $options.enhance)
            Picker("Print sheet", selection: $options.sheet) { ForEach(PrintSheet.allCases) { Text($0.title).tag($0) } }
            if options.sheet != .none {
                let l = options.sheet.layout(for: s)
                Text("\(l.cols * l.rows) photos per sheet, with cut marks. Print at 100% / actual size.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } result: {
            if let error { ErrorText(error) }
            if analyzing { ProgressView("Finding your face…") }
            ToolJobProgress(toolID: IDPhotoTool.id)
            if let preview {
                HStack {
                    Spacer()
                    Image(uiImage: preview).resizable().scaledToFit()
                        .frame(maxHeight: 320)
                        .overlay { HeadGuide(standard: IDPhotoStandards.standard(id: options.standardID)) }
                        .shadow(radius: 6)
                        .accessibilityLabel("ID photo preview")
                    Spacer()
                }
                ForEach(rules) { r in
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.name).font(.subheadline.weight(.medium))
                            Text(r.hint).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: r.status == .pass ? "checkmark.circle.fill" : r.status == .warn ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(r.status == .pass ? .green : r.status == .warn ? .orange : .red)
                    }
                }
            } else if urls.isEmpty {
                Text("Pick or take a portrait photo.").foregroundStyle(.secondary)
            }
            ImageResultsView(results)
        }
        .sheet(isPresented: $showCamera) { CameraPicker(front: true) { urls = [$0] }.ignoresSafeArea() }
        .acceptsFileDrops { urls = Array($0.prefix(1)) }
        .task(id: urls.first) { await analyze() }
        .task(id: options) { await renderPreview() }
    }

    private func analyze() async {
        error = nil; analysis = nil; preview = nil; rules = []; results = []
        guard let url = urls.first, let item = ImageItem.expand([url]).first else { return }
        analyzing = true
        let result = await Task.detached(priority: .userInitiated) { () -> Result<(FaceGeometry, CIImage?, CGImage), Error> in
            Result {
                let img = try item.load(maxPixel: 4096)
                let (face, mask) = try IDPhotoEngine.analyze(img)
                return (face, mask, img)
            }
        }.value
        analyzing = false
        switch result {
        case .success(let a): analysis = a; await renderPreview()
        case .failure(let e): error = e.localizedDescription
        }
    }

    private func renderPreview() async {
        guard let a = analysis else { return }
        let (face, mask, img) = a
        var o = options
        o.dpi = 150
        let full = options
        let out = await Task.detached(priority: .userInitiated) { () -> (UIImage?, [IDRuleResult]) in
            let photo = try? IDPhotoEngine.render(img, face: face, mask: mask, options: o)
            return (photo.map { UIImage(cgImage: $0) }, IDPhotoEngine.check(face: face, mask: mask, image: img, options: full))
        }.value
        preview = out.0
        rules = out.1
    }

    private func run() async {
        guard let url = urls.first, let item = ImageItem.expand([url]).first else { return }
        error = nil; results = []
        do {
            let out = try await JobRunner.shared.run(IDPhotoOperation(item: item), options: options, title: item.displayName) {
                JobSummary("ID photo, \($0.results.count) file\($0.results.count == 1 ? "" : "s")", outputs: $0.results.map(\.output))
            }
            results = out.results
            rules = out.rules
            Haptics.success()
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}

/// Faint lines showing the allowed crown and chin band on the preview.
struct HeadGuide: View {
    let standard: IDPhotoStandard
    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let pxPerMM = h / standard.heightMM
            let head = standard.headTargetMM * pxPerMM
            let crown = (standard.heightMM * pxPerMM - head) * standard.topShare
            Path { p in
                for y in [crown, crown + head] {
                    p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: geo.size.width * 0.12, y: y))
                    p.move(to: CGPoint(x: geo.size.width * 0.88, y: y)); p.addLine(to: CGPoint(x: geo.size.width, y: y))
                }
            }
            .stroke(.cyan.opacity(0.8), lineWidth: 1.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
