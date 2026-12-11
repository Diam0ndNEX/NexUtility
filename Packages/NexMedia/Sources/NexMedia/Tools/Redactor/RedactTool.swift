import SwiftUI
import NexCore
import NexUI

/// Media › Privacy Redactor.
public enum RedactTool {
    public static let id = "media.redact"
    public static let info = ToolInfo(
        id: id,
        title: "Privacy Redactor",
        subtitle: "Find and hide faces, phone numbers, emails, addresses, cards and QR codes in photos, screenshots and PDFs",
        symbol: "eye.slash",
        category: .media,
        keywords: ["redact", "blur", "pixelate", "censor", "hide", "privacy", "faces", "screenshot", "phone number", "email",
                   "address", "credit card", "iban", "qr code", "anonymize", "black bar", "sensitive"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { RedactView() } }

    static var builtInPresets: [(String, RedactOperation.Options)] {
        var screenshot = RedactOperation.Options()
        screenshot.kinds = [.email, .phone, .card, .iban, .barcode, .address, .face]
        screenshot.style.text = .solid
        var faces = RedactOperation.Options()
        faces.kinds = [.face]; faces.style.faces = .blur
        var everything = RedactOperation.Options()
        everything.kinds = Set(RedactionKind.detectable.filter { $0 != .allText })
        var allText = RedactOperation.Options()
        allText.kinds = [.allText, .face, .barcode]
        return [("Screenshot safe", screenshot), ("Faces only", faces), ("Everything", everything), ("All text and faces", allText)]
    }
}

struct RedactView: View {
    @State private var urls: [URL] = []
    @State private var items: [ImageItem] = []
    @State private var current: ImageItem?
    @State private var image: UIImage?
    @State private var regions: [RedactionRegion] = []
    @State private var reviewed: [ImageItem: [RedactionRegion]] = [:]
    @State private var undo: [[RedactionRegion]] = []
    @State private var drawing = false
    @State private var showPreview = false
    @State private var previewImage: UIImage?
    @State private var detecting = false
    @State private var options = RedactOperation.Options()
    @State private var results: [ImageResult] = []
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: items.count > 1 ? "Redact \(items.count) Images" : "Redact and Save", canRun: !items.isEmpty, run: { await run() }) {
            ImagePickerBar(urls: $urls) { results = [] }
            ImageStrip(urls: $urls) { results = [] }
            if items.count > 1 {
                Picker("Review", selection: $current) {
                    ForEach(items, id: \.self) { Text($0.displayName).tag(ImageItem?.some($0)) }
                }
                Text("Images you don't review are redacted automatically with the selected kinds.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let image {
                editor(image)
            } else if urls.isEmpty {
                Text("Pick photos, screenshots or PDFs. Faces, phone numbers, emails, addresses, card numbers, IBANs and QR codes are found on this device; nothing is uploaded.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } options: {
            PresetMenu(toolID: RedactTool.id, builtIn: RedactTool.builtInPresets, options: $options)
            OptionGroup("Find") {
                ForEach(RedactionKind.detectable) { kind in
                    Toggle(isOn: Binding(get: { options.kinds.contains(kind) },
                                         set: { if $0 { options.kinds.insert(kind) } else { options.kinds.remove(kind) } })) {
                        Label(kind.title, systemImage: kind.symbol)
                    }
                }
            }
            OptionGroup("Style") {
                Picker("Faces and people", selection: $options.style.faces) { ForEach(RedactionStyle.allCases) { Text($0.title).tag($0) } }
                Picker("Text and codes", selection: $options.style.text) { ForEach(RedactionStyle.allCases) { Text($0.title).tag($0) } }
                if options.style.faces == .solid || options.style.text == .solid {
                    HexColorPicker("Cover colour", hex: $options.style.color)
                }
                ValueSlider("Margin", value: $options.style.paddingPercent, in: 0...3, step: 0.1) { String(format: "%.1f%%", $0) }
            }
            Text("Redactions are burned into the pixels and all metadata is removed. PDFs are flattened to images so hidden text can't be copied.")
                .font(.caption).foregroundStyle(.secondary)
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: RedactTool.id)
            ImageResultsView(results)
            if results.isEmpty && error == nil {
                Text("Review the boxes, then Redact and Save. Results go to NexUtility Output › Redacted.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .acceptsFileDrops { urls.append(contentsOf: $0.filter { !urls.contains($0) }) }
        .onAppear {
            if DemoMode.isActive && urls.isEmpty { urls = Array(ImageDemo.samples().suffix(1)) }
        }
        .onChange(of: urls) {
            items = ImageItem.expand(urls)
            reviewed = reviewed.filter { items.contains($0.key) }
            if current == nil || !items.contains(current!) { current = items.first }
        }
        .onChange(of: current) { old, _ in
            if let old, !regions.isEmpty || reviewed[old] != nil { reviewed[old] = regions }
        }
        .task(id: current) { await loadCurrent() }
        .onChange(of: options.kinds) { if let current, reviewed[current] == nil { Task { await detect() } } }
        .task(id: PreviewKey(regions: regions, style: options.style, on: showPreview)) { await renderPreview() }
    }

    private struct PreviewKey: Hashable { let regions: [RedactionRegion]; let style: RedactionRenderer.Style; let on: Bool }

    // MARK: Editor

    @ViewBuilder private func editor(_ image: UIImage) -> some View {
        RedactionCanvas(image: showPreview ? (previewImage ?? image) : image, regions: $regions, drawing: drawing,
                        showBoxes: !showPreview) { change in
            undo.append(regions)
            change(&regions)
            if let current { reviewed[current] = regions }
        }
        .frame(height: 380)
        HStack(spacing: 10) {
            Toggle(isOn: $drawing) { Label("Draw", systemImage: "hand.draw") }.toggleStyle(.button)
            Toggle(isOn: $showPreview) { Label("Preview", systemImage: "eye") }.toggleStyle(.button)
            Spacer()
            Button { if let last = undo.popLast() { regions = last; if let current { reviewed[current] = regions } } } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(undo.isEmpty)
            .accessibilityLabel("Undo")
            Button { Task { await detect(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel("Detect again")
        }
        .buttonStyle(.bordered)
        if detecting {
            ProgressView("Looking for sensitive content…")
        } else {
            let enabled = regions.filter(\.enabled)
            let counts = Dictionary(grouping: enabled, by: \.kind).map { "\($0.value.count) \($0.key.title.lowercased())" }.sorted()
            Text(enabled.isEmpty ? "Nothing found. Turn on Draw and drag over areas to hide."
                 : "Hiding " + counts.joined(separator: ", ") + ". Tap a box to keep that area visible.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func loadCurrent() async {
        showPreview = false; undo = []
        guard let item = current else { image = nil; regions = []; return }
        image = await Task.detached(priority: .userInitiated) { (try? item.load(maxPixel: 2048)).map { UIImage(cgImage: $0) } }.value
        if let saved = reviewed[item] { regions = saved } else { await detect() }
    }

    private func detect(force: Bool = false) async {
        guard let item = current else { return }
        detecting = true
        let kinds = options.kinds
        let manual = regions.filter { $0.kind == .manual }
        let found = await Task.detached(priority: .userInitiated) { () -> Result<[RedactionRegion], Error> in
            Result { try RedactionDetector.detect(try item.load(maxPixel: item.page != nil ? 2400 : 4096), kinds: kinds) }
        }.value
        detecting = false
        switch found {
        case .success(let r):
            if force { undo.append(regions) }
            regions = r + manual
            if force { reviewed[item] = regions }
        case .failure(let e): error = "Detection failed: \(e.localizedDescription)"
        }
    }

    private func renderPreview() async {
        guard showPreview, let item = current else { previewImage = nil; return }
        let regs = regions, style = options.style
        previewImage = await Task.detached(priority: .userInitiated) {
            guard let cg = try? item.load(maxPixel: 1600), let out = try? RedactionRenderer.apply(cg, regions: regs, style: style) else { return nil }
            return UIImage(cgImage: out)
        }.value
    }

    private func run() async {
        error = nil; results = []
        if let current { reviewed[current] = regions }
        let op = RedactOperation(items: items, reviewed: reviewed)
        do {
            results = try await JobRunner.shared.run(op, options: options, title: items.count == 1 ? items[0].displayName : "\(items.count) images") {
                JobSummary("Redacted \($0.count) file\($0.count == 1 ? "" : "s")", outputs: $0.map(\.output))
            }
            Haptics.success()
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}

/// The image with its redaction boxes: tap to toggle, drag to draw a new box in draw mode.
struct RedactionCanvas: View {
    let image: UIImage
    @Binding var regions: [RedactionRegion]
    let drawing: Bool
    let showBoxes: Bool
    /// Every change goes through here so it can be undone.
    let edit: ((inout [RedactionRegion]) -> Void) -> Void
    @State private var dragRect: CGRect?

    var body: some View {
        GeometryReader { geo in
            let fit = Self.fitted(image.size, in: geo.size)
            ZStack(alignment: .topLeading) {
                Image(uiImage: image).resizable().scaledToFit().frame(width: geo.size.width, height: geo.size.height)
                if showBoxes {
                    ForEach(regions) { r in
                        let rect = CGRect(x: fit.minX + r.rect.minX * fit.width, y: fit.minY + r.rect.minY * fit.height,
                                          width: r.rect.width * fit.width, height: r.rect.height * fit.height)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(r.enabled ? Self.color(r.kind).opacity(0.35) : .clear)
                            .overlay(RoundedRectangle(cornerRadius: 3)
                                .strokeBorder(Self.color(r.kind), style: StrokeStyle(lineWidth: 2, dash: r.enabled ? [] : [5, 4])))
                            .frame(width: max(rect.width, 8), height: max(rect.height, 8))
                            .position(x: rect.midX, y: rect.midY)
                            .onTapGesture {
                                guard !drawing else { return }
                                edit { list in
                                    if let i = list.firstIndex(where: { $0.id == r.id }) {
                                        if list[i].kind == .manual { list.remove(at: i) } else { list[i].enabled.toggle() }
                                    }
                                }
                                Haptics.tap()
                            }
                            .accessibilityLabel("\(r.kind.title)\(r.text.map { ": \($0)" } ?? "")")
                            .accessibilityValue(r.enabled ? "Hidden" : "Visible")
                            .accessibilityAddTraits(.isButton)
                    }
                }
                if let d = dragRect {
                    Rectangle().fill(.red.opacity(0.25)).overlay(Rectangle().strokeBorder(.red, lineWidth: 2))
                        .frame(width: d.width, height: d.height).position(x: d.midX, y: d.midY)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4).onChanged { v in
                dragRect = CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y),
                                  width: abs(v.location.x - v.startLocation.x), height: abs(v.location.y - v.startLocation.y))
                    .intersection(fit)
            }.onEnded { _ in
                if let d = dragRect, d.width > 6, d.height > 6, fit.width > 0 {
                    let unit = CGRect(x: (d.minX - fit.minX) / fit.width, y: (d.minY - fit.minY) / fit.height,
                                      width: d.width / fit.width, height: d.height / fit.height)
                    edit { $0.append(RedactionRegion(kind: .manual, rect: unit)) }
                    Haptics.tap()
                }
                dragRect = nil
            }, isEnabled: drawing)
        }
    }

    static func fitted(_ size: CGSize, in box: CGSize) -> CGRect {
        let s = min(box.width / max(size.width, 1), box.height / max(size.height, 1))
        let w = size.width * s, h = size.height * s
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    static func color(_ kind: RedactionKind) -> Color {
        switch kind {
        case .face, .person: .yellow
        case .card, .iban: .red
        case .barcode: .purple
        case .manual: .orange
        default: .cyan
        }
    }
}
