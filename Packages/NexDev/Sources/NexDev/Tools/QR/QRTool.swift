import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import NexCore
import NexUI
#if canImport(UIKit)
import UIKit
#endif

/// Developer › QR and Barcode Studio.
public enum QRTool {
    public static let id = "developer.qr"
    public static let info = ToolInfo(
        id: id, title: "QR and Barcode Studio",
        subtitle: "Styled QR codes for links, Wi-Fi, contacts, events and more; Aztec, PDF417, Code 128, EAN-13; saved library",
        symbol: "qrcode", category: .developer,
        keywords: ["qr", "qr code", "barcode", "generator", "wifi qr", "wi-fi", "vcard", "contact", "mecard", "event", "calendar",
                   "location", "sms", "email", "social", "aztec", "pdf417", "code128", "ean", "upc", "logo", "svg", "print",
                   "menu", "review", "static", "no tracking", "library", "batch"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { QRToolView() } }
}

/// Lets ShareLink render the image only when the person actually shares.
struct CodePNG: Transferable {
    let layout: CodeLayout
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            await MainActor.run { CodeExporter.png(item.layout, longSide: 1024) } ?? Data()
        }
    }
}

struct QRToolView: View {
    enum StyleTab: String, CaseIterable, Identifiable {
        case shape = "Shape", color = "Color", logo = "Logo", text = "Text"
        var id: String { rawValue }
    }
    enum ScanState: Equatable { case idle, checking, ok, mismatch(String), unreadable }
    struct ExportItem { let data: Data; let type: UTType; let name: String }

    @State private var content = QRContent()
    @State private var style = CodeStyle()
    @State private var loaded = false
    @State private var styleTab: StyleTab = .shape
    @State private var scan: ScanState = .idle
    @State private var exportSize = 1024.0
    @State private var exportItem: ExportItem?
    @State private var showLibrary = false
    @State private var showBatch = false
    @State private var saving = false
    @State private var saveName = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var stores = LibraryStores.shared

    private static let storageKey = "dev.qr.current"

    private var document: QRDocument { QRDocument(name: saveName, content: content, style: style) }
    private var payload: String { document.payload }

    private var matrixResult: Result<CodeMatrix, Error> {
        if !style.symbology.isLinear, let m = content.missing { return .failure(QRMessage(text: m)) }
        return Result { try CodeGenerator.matrix(for: payload, symbology: style.symbology, correction: style.effectiveCorrection) }
    }

    var body: some View {
        ToolScreen {
            contentInput
        } options: {
            styleOptions
        } result: {
            resultView
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { showBatch = true } label: { Label("Batch", systemImage: "square.stack.3d.up") }
                Button { showLibrary = true } label: { Label("Library", systemImage: "books.vertical") }
            }
        }
        .sheet(isPresented: $showLibrary) {
            QRLibrarySheet { doc in content = doc.content; style = doc.style; saveName = doc.name }
        }
        .sheet(isPresented: $showBatch) { QRBatchSheet(style: style, type: content.type) }
        .alert("Save to Library", isPresented: $saving) {
            TextField("Name", text: $saveName)
            Button("Save") { save() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Saved codes sync with iCloud and stay searchable.") }
        .fileExporter(isPresented: Binding(get: { exportItem != nil }, set: { if !$0 { exportItem = nil } }),
                      document: exportItem.map { BinaryDocument(data: $0.data) }, contentType: exportItem?.type ?? .png,
                      defaultFilename: exportItem?.name ?? "QR Code") { result in
            if case .success = result { Haptics.success() }
            exportItem = nil
        }
        .onAppear(perform: load)
        .onChange(of: content) { persist() }
        .onChange(of: style) { persist() }
        .task(id: scanKey) { await autoScan() }
        .onChange(of: photoItem) { Task { await loadLogo() } }
    }

    // MARK: Input

    @ViewBuilder private var contentInput: some View {
        Picker("Code type", selection: $style.symbology) {
            ForEach(CodeSymbology.allCases) { Text($0.title).tag($0) }
        }
        if style.symbology.isLinear {
            TextField(style.symbology == .ean13 ? "12 or 13 digits" : "Text (letters, digits, symbols)", text: $content.text)
                .keyboardType(style.symbology == .ean13 ? .numberPad : .asciiCapable)
                .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
            if style.symbology == .ean13, let d = EAN13.digits(content.text), d.count == 13, content.text.filter(\.isNumber).count == 12 {
                Text("Check digit added: \(d)").font(.caption).foregroundStyle(.secondary)
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(QRContentType.allCases) { t in
                        Button { content.type = t } label: {
                            Label(t.title, systemImage: t.symbol)
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(content.type == t ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            QRContentForm(content: $content, onCaption: { style.caption = $0 })
        }
        Menu {
            ForEach(QRTemplate.all) { t in
                Button { t.apply(&content, &style); Haptics.tap() } label: { Label(t.title, systemImage: t.symbol) }
            }
        } label: { Label("Templates", systemImage: "rectangle.stack") }
        Label("Codes are static: the content is inside the code itself. Nothing is tracked and nothing expires.",
              systemImage: "lock.shield")
            .font(.caption).foregroundStyle(.secondary)
    }

    // MARK: Style

    @ViewBuilder private var styleOptions: some View {
        Picker("Style", selection: $styleTab) { ForEach(StyleTab.allCases) { Text($0.rawValue).tag($0) } }
            .pickerStyle(.segmented)
        switch styleTab {
        case .shape:
            if style.symbology == .qr || style.symbology == .aztec {
                Picker("Error correction", selection: $style.correction) { ForEach(CorrectionLevel.allCases) { Text($0.title).tag($0) } }
                    .disabled(style.logoPNG != nil && style.symbology == .qr)
                if style.logoPNG != nil && style.symbology == .qr {
                    HintText("High error correction is used while a logo is on the code.")
                }
            }
            if style.symbology == .qr || style.symbology == .aztec {
                Picker("Modules", selection: $style.moduleShape) { ForEach(ModuleShape.allCases) { Text($0.title).tag($0) } }
            }
            if style.symbology == .qr {
                Picker("Eye frame", selection: $style.eyeFrame) { ForEach(EyeShape.allCases) { Text($0.title).tag($0) } }
                Picker("Eye center", selection: $style.eyeBall) { ForEach(EyeShape.allCases) { Text($0.title).tag($0) } }
            }
            Stepper("Margin: \(style.quietZone) modules", value: $style.quietZone, in: 0...12)
            if style.quietZone < style.symbology.quietZone {
                HintText("Scanners expect a margin of \(style.symbology.quietZone) modules. Less can still work on a plain background.")
            }
            VStack(alignment: .leading) {
                Text("Rounded corners: \(Int(style.cornerRadius))%").font(.subheadline)
                Slider(value: $style.cornerRadius, in: 0...40, step: 1)
            }
        case .color:
            Picker("Fill", selection: $style.fill) { ForEach(FillKind.allCases) { Text($0.title).tag($0) } }
            hexPicker(style.fill == .solid ? "Code color" : "Start color", $style.foreground)
            if style.fill != .solid {
                hexPicker("End color", $style.foreground2)
                if style.fill == .linear {
                    VStack(alignment: .leading) {
                        Text("Angle: \(Int(style.gradientAngle))°").font(.subheadline)
                        Slider(value: $style.gradientAngle, in: 0...360, step: 15)
                    }
                }
            }
            if style.symbology == .qr {
                Toggle("Different eye color", isOn: $style.customEyeColor)
                if style.customEyeColor { hexPicker("Eye color", $style.eyeColor) }
            }
            Toggle("Transparent background", isOn: $style.transparentBackground)
            if !style.transparentBackground { hexPicker("Background", $style.background) }
            Button { let f = style.foreground; style.foreground = style.background; style.background = f } label: {
                Label("Swap Code and Background", systemImage: "arrow.left.arrow.right")
            }
        case .logo:
            if style.symbology == .qr {
                PhotosPicker(selection: $photoItem, matching: .images) { Label("Choose Logo from Photos", systemImage: "photo") }
                FilePickerButton("Choose Logo from Files", types: [.image], multiple: false) { urls in
                    if let u = urls.first { loadLogo(url: u) }
                }
                if style.logoPNG != nil {
                    VStack(alignment: .leading) {
                        Text("Logo size: \(Int(style.logoScale * 100))% of the code").font(.subheadline)
                        Slider(value: $style.logoScale, in: 0.12...0.3, step: 0.01)
                    }
                    Toggle("Clear space behind the logo", isOn: $style.clearBehindLogo)
                    Button(role: .destructive) { style.logoPNG = nil; photoItem = nil } label: { Label("Remove Logo", systemImage: "trash") }
                }
                HintText("Keep logos small. The scan check below tells you if the code still reads.")
            } else {
                HintText("Logos are available on QR codes.")
            }
        case .text:
            TextField("Caption, e.g. Scan me", text: $style.caption, axis: .vertical).lineLimit(1...3)
            Picker("Position", selection: $style.captionBelow) {
                Text("Below").tag(true)
                Text("Above").tag(false)
            }
            .pickerStyle(.segmented)
            if style.symbology == .ean13, let d = EAN13.digits(content.text) {
                Button { style.caption = d } label: { Label("Print the digits under the bars", systemImage: "textformat.123") }
            }
        }
    }

    private func hexPicker(_ title: String, _ hex: Binding<String>) -> some View {
        ColorPicker(title, selection: Binding(get: { (RGBColor(hex: hex.wrappedValue) ?? RGBColor(r: 0, g: 0, b: 0)).swiftUI },
                                              set: { hex.wrappedValue = RGBColor($0).hex }), supportsOpacity: false)
    }

    // MARK: Result

    @ViewBuilder private var resultView: some View {
        switch matrixResult {
        case .failure(let error):
            if let m = error as? QRMessage {
                HintText(m.text)
            } else {
                ErrorText(error.localizedDescription)
            }
        case .success(let matrix):
            let layout = CodeLayout(geometry: CodeGeometry(matrix: matrix, style: style))
            CodeImageView(layout: layout, logo: style.logoImage)
                .frame(maxWidth: 420, maxHeight: 420)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(style.transparentBackground ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                            in: RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("\(style.symbology.title) preview")
                .contextMenu { copyImageButton(layout) }
            scanRow
            contrastWarning
            infoRows(matrix)
            HStack {
                ShareLink(item: CodePNG(layout: layout), preview: SharePreview(content.summary.isEmpty ? style.symbology.title : content.summary,
                                                                               image: Image(systemName: "qrcode"))) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                Spacer()
                copyImageButton(layout)
                Spacer()
                Button { saveName = saveName.isEmpty ? defaultName : saveName; saving = true } label: { Label("Save", systemImage: "bookmark") }
            }
            .buttonStyle(.borderless)
            Picker("PNG size", selection: $exportSize) {
                Text("512 px").tag(512.0)
                Text("1024 px").tag(1024.0)
                Text("2048 px").tag(2048.0)
                Text("4096 px").tag(4096.0)
            }
            HStack {
                Button("PNG") { export(layout, .png) }
                Button("SVG") { export(layout, .svg) }
                Button("PDF") { export(layout, .pdf) }
            }
            .buttonStyle(.bordered)
            HintText("SVG and PDF stay sharp at any print size.")
        }
    }

    @ViewBuilder private func copyImageButton(_ layout: CodeLayout) -> some View {
        Button {
            #if canImport(UIKit)
            if let d = CodeExporter.png(layout, longSide: exportSize), let img = UIImage(data: d) {
                UIPasteboard.general.image = img
                Haptics.success()
            }
            #endif
        } label: { Label("Copy Image", systemImage: "doc.on.doc") }
    }

    @ViewBuilder private var scanRow: some View {
        switch scan {
        case .idle, .checking:
            Label("Checking that it scans…", systemImage: "viewfinder").font(.callout).foregroundStyle(.secondary)
        case .ok:
            Label("Scans correctly", systemImage: "checkmark.seal.fill").font(.callout).foregroundStyle(.green)
        case .mismatch(let read):
            VStack(alignment: .leading, spacing: 4) {
                Label("Scans, but reads differently", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                Text(read).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(3)
            }
        case .unreadable:
            VStack(alignment: .leading, spacing: 4) {
                Label("Couldn't read this code", systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red)
                Text("Try more contrast, a smaller logo, plainer shapes or a bigger margin.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var contrastWarning: some View {
        let fg = RGBColor(hex: style.foreground) ?? RGBColor(r: 0, g: 0, b: 0)
        let bg = style.transparentBackground ? RGBColor(r: 1, g: 1, b: 1) : (RGBColor(hex: style.background) ?? RGBColor(r: 1, g: 1, b: 1))
        let ratio = RGBColor.contrast(fg, bg)
        if ratio < 3 {
            Label(String(format: "Low contrast (%.1f:1). Aim for at least 4:1.", ratio), systemImage: "circle.lefthalf.filled")
                .font(.caption).foregroundStyle(.orange)
        } else if fg.luminance > bg.luminance {
            Label("Light code on dark background: some older scanners can't read inverted codes.", systemImage: "circle.lefthalf.filled")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    @ViewBuilder private func infoRows(_ m: CodeMatrix) -> some View {
        if let v = m.qrVersion, style.symbology == .qr {
            ValueRow("Size", "Version \(v), \(m.width)×\(m.height) modules")
            ValueRow("Error correction", style.effectiveCorrection.title)
        } else {
            ValueRow("Size", m.isLinear ? "\(m.width) modules wide" : "\(m.width)×\(m.height) modules")
        }
        ValueRow("Content", "\(payload.utf8.count) bytes")
        if style.symbology == .qr {
            let minCm = Double(m.width + style.quietZone * 2) * 0.033
            ValueRow("Smallest print", String(format: "about %.1f cm wide", max(2, minCm)))
        }
        DisclosureGroup("Encoded text") {
            Text(payload).font(.caption.monospaced()).textSelection(.enabled)
            CopyButton(payload)
        }
    }

    private var defaultName: String {
        let s = content.summary.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? style.symbology.title : (style.symbology.isLinear ? content.text : "\(content.type.title): \(s)")
    }

    private var scanKey: String {
        guard case .success = matrixResult else { return "" }
        let s = (try? JSONEncoder().encode(style)).map { $0.base64EncodedString().suffix(64) } ?? ""
        return payload + "|" + String(s) + "\(style.logoPNG?.count ?? 0)"
    }

    // MARK: Actions

    private func autoScan() async {
        guard case .success(let matrix) = matrixResult else { scan = .idle; return }
        scan = .checking
        try? await Task.sleep(for: .milliseconds(500))
        if Task.isCancelled { return }
        let layout = CodeLayout(geometry: CodeGeometry(matrix: matrix, style: style))
        guard let img = CodeExporter.cgImage(layout, longSide: 900) else { scan = .unreadable; return }
        let expected = payload
        let found = await CodeExporter.scan(img)
        if Task.isCancelled { return }
        if found.contains(expected) || found.contains(where: { Self.equivalent($0, expected) }) { scan = .ok }
        else if let first = found.first { scan = .mismatch(first) }
        else { scan = .unreadable }
    }

    /// Vision drops the EAN check digit sometimes and trims line endings; treat those as the same.
    static func equivalent(_ a: String, _ b: String) -> Bool {
        let na = a.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let nb = b.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if na == nb { return true }
        if let d = EAN13.digits(nb), d == na || d.hasPrefix(na) { return true }
        return false
    }

    private func export(_ layout: CodeLayout, _ type: UTType) {
        let base = defaultName.replacingOccurrences(of: "/", with: "-").prefix(60)
        let data: Data?
        switch type {
        case .svg: data = Data(layout.svg(logoPNG: style.logoPNG).utf8)
        case .pdf: data = CodeExporter.pdf(layout)
        default: data = CodeExporter.png(layout, longSide: exportSize)
        }
        guard let data else { Haptics.error(); return }
        exportItem = ExportItem(data: data, type: type, name: String(base))
    }

    private func save() {
        let name = saveName.trimmingCharacters(in: .whitespaces).isEmpty ? defaultName : saveName
        var doc = document
        doc.name = name
        do {
            try stores.savePreset(doc, name: name, toolID: QRTool.id)
            Haptics.success()
        } catch { Haptics.error() }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if DemoMode.isActive {
            content = QRContent(type: .wifi)
            content.ssid = "Nex Guest"; content.password = "welcome-2027"
            style.caption = "Scan to join the Wi-Fi"
            style.moduleShape = .rounded; style.eyeFrame = .rounded; style.eyeBall = .circle
            style.fill = .linear; style.foreground = "#1E3A8A"; style.foreground2 = "#7C3AED"
            return
        }
        if let d = UserDefaults.standard.data(forKey: Self.storageKey),
           let doc = try? JSONDecoder().decode(QRDocument.self, from: d) {
            content = doc.content; style = doc.style
        }
    }

    private func persist() {
        guard loaded, !DemoMode.isActive else { return }
        if let d = try? JSONEncoder().encode(document) { UserDefaults.standard.set(d, forKey: Self.storageKey) }
    }

    private func loadLogo() async {
        guard let item = photoItem, let data = try? await item.loadTransferable(type: Data.self) else { return }
        setLogo(data)
    }

    private func loadLogo(url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let d = try? Data(contentsOf: url) { setLogo(d) }
    }

    private func setLogo(_ data: Data) {
        #if canImport(UIKit)
        guard let img = UIImage(data: data) else { Haptics.error(); return }
        let side: CGFloat = 256
        let scale = min(1, side / max(img.size.width, img.size.height))
        let size = CGSize(width: max(1, img.size.width * scale), height: max(1, img.size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = UIGraphicsImageRenderer(size: size, format: format).pngData { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        style.logoPNG = png
        Haptics.success()
        #endif
    }
}

struct QRMessage: Error { let text: String }

// MARK: - Content form

struct QRContentForm: View {
    @Binding var content: QRContent
    var onCaption: (String) -> Void

    var body: some View {
        switch content.type {
        case .url:
            TextField("https://example.com", text: $content.text)
                .keyboardType(.URL).textContentType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
            PasteRow { content.text = $0 }
        case .text:
            TextField("Any text", text: $content.text, axis: .vertical).lineLimit(2...8)
            PasteRow { content.text = $0 }
        case .wifi:
            TextField("Network name (SSID)", text: $content.ssid).autocorrectionDisabled().textInputAutocapitalization(.never)
            Picker("Security", selection: $content.security) { ForEach(WiFiSecurity.allCases) { Text($0.title).tag($0) } }
            if content.security != .none {
                TextField("Password", text: $content.password).font(.body.monospaced())
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Toggle("Hidden network", isOn: $content.hidden)
            Button {
                onCaption(content.security == .none ? "Wi-Fi: \(content.ssid)" : "Wi-Fi: \(content.ssid)\nPassword: \(content.password)")
            } label: { Label("Print Network and Password Under the Code", systemImage: "text.below.photo") }
                .disabled(content.ssid.isEmpty)
        case .contact:
            HStack {
                TextField("First name", text: $content.firstName).textContentType(.givenName)
                TextField("Last name", text: $content.lastName).textContentType(.familyName)
            }
            TextField("Company", text: $content.organization).textContentType(.organizationName)
            TextField("Job title", text: $content.jobTitle).textContentType(.jobTitle)
            TextField("Phone", text: $content.phone).keyboardType(.phonePad).textContentType(.telephoneNumber)
            TextField("Mobile", text: $content.mobile).keyboardType(.phonePad)
            TextField("Email", text: $content.email).keyboardType(.emailAddress).textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
            TextField("Website", text: $content.website).keyboardType(.URL).textInputAutocapitalization(.never)
            TextField("Street", text: $content.street).textContentType(.streetAddressLine1)
            HStack {
                TextField("Postal code", text: $content.postalCode).textContentType(.postalCode)
                TextField("City", text: $content.city).textContentType(.addressCity)
            }
            TextField("Country", text: $content.country).textContentType(.countryName)
            TextField("Note", text: $content.note, axis: .vertical)
        case .email:
            TextField("Address", text: $content.email).keyboardType(.emailAddress).textInputAutocapitalization(.never)
            TextField("Subject", text: $content.subject)
            TextField("Message", text: $content.body, axis: .vertical).lineLimit(2...6)
        case .sms:
            TextField("Phone number", text: $content.phone).keyboardType(.phonePad)
            TextField("Message", text: $content.body, axis: .vertical).lineLimit(2...6)
        case .phone:
            TextField("Phone number with country code", text: $content.phone).keyboardType(.phonePad)
        case .location:
            HStack {
                TextField("Latitude", text: $content.latitude).keyboardType(.numbersAndPunctuation)
                TextField("Longitude", text: $content.longitude).keyboardType(.numbersAndPunctuation)
            }
            PasteRow(title: "Paste Coordinates") { s in
                let nums = s.components(separatedBy: CharacterSet(charactersIn: ", ;")).compactMap { Double($0) }
                if nums.count >= 2 { content.latitude = String(nums[0]); content.longitude = String(nums[1]) }
            }
            TextField("Place name (optional)", text: $content.placeName)
            Toggle("Open in Apple Maps (otherwise geo: link)", isOn: $content.useAppleMaps)
        case .event:
            TextField("Title", text: $content.eventTitle)
            Toggle("All day", isOn: $content.allDay)
            DatePicker("Starts", selection: $content.eventStart, displayedComponents: content.allDay ? [.date] : [.date, .hourAndMinute])
            DatePicker("Ends", selection: $content.eventEnd, in: content.eventStart..., displayedComponents: content.allDay ? [.date] : [.date, .hourAndMinute])
            TextField("Location", text: $content.eventLocation)
            TextField("Notes", text: $content.note, axis: .vertical)
        case .social:
            Picker("Network", selection: $content.platform) { ForEach(SocialPlatform.allCases) { Text($0.title).tag($0) } }
            TextField(content.platform.placeholder, text: $content.text).autocorrectionDisabled().textInputAutocapitalization(.never)
        case .crypto:
            Picker("Coin", selection: $content.coin) {
                Text("Bitcoin").tag("bitcoin")
                Text("Ethereum").tag("ethereum")
                Text("Litecoin").tag("litecoin")
                Text("Monero").tag("monero")
            }
            TextField("Wallet address", text: $content.text).font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
            TextField("Amount (optional)", text: $content.amount).keyboardType(.decimalPad)
        }
    }
}

struct PasteRow: View {
    var title = "Paste"
    let onPaste: (String) -> Void
    var body: some View {
        Button {
            if let s = Clipboard.string { onPaste(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        } label: { Label(title, systemImage: "doc.on.clipboard") }
            .buttonStyle(.borderless)
    }
}
