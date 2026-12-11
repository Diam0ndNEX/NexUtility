import SwiftUI
import Charts
import NexCore
import NexUI
#if canImport(UIKit)
import UIKit
import CoreImage.CIFilterBuiltins
#endif

// MARK: History and saved hosts

@MainActor
enum NetHistory {
    /// Adds a finished run to the app-wide History (skipped in the UI tour).
    static func add(_ toolID: String, title: String, summary: String, status: HistoryRecord.Status = .succeeded, started: Date) {
        add(toolID, title: title, summary: summary, status: status, started: started, options: Optional<String>.none)
    }

    static func add<O: Encodable>(_ toolID: String, title: String, summary: String, status: HistoryRecord.Status = .succeeded,
                                  started: Date, options: O?) {
        guard !DemoMode.isActive else { return }
        let json = options.flatMap { try? NexJSON.encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        LibraryStores.shared.history.upsert(HistoryRecord(toolID: toolID, title: title, summary: summary, status: status,
                                                          startedAt: started, duration: Date().timeIntervalSince(started), optionsJSON: json))
    }
}

/// A host the user saved with a label (shared by ping, traceroute, port scan, DNS…). Synced like other records.
public struct SavedHostRecord: SyncRecord, Hashable {
    public var id: String
    public var host: String
    public var label: String
    public var modifiedAt: Date
    public var isDeleted: Bool
    public init(host: String, label: String) {
        id = host.lowercased(); self.host = host; self.label = label; modifiedAt = Date(); isDeleted = false
    }
}

@MainActor
@Observable
final class NetStores {
    static let shared = NetStores()
    let hosts = RecordStore<SavedHostRecord>(name: "net-hosts")
    let speedTests = RecordStore<SpeedTestRecord>(name: "net-speedtests", limit: 1000)
    let knownDevices = RecordStore<KnownDeviceRecord>(name: "net-lan-devices", limit: 500)
    /// Recently typed hosts (not synced, small).
    var recentHosts: [String] {
        get { UserDefaults.standard.stringArray(forKey: "net.recentHosts") ?? [] }
        set { UserDefaults.standard.set(Array(newValue.prefix(12)), forKey: "net.recentHosts") }
    }
    func noteHost(_ h: String) {
        let t = h.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !DemoMode.isActive else { return }
        recentHosts = [t] + recentHosts.filter { $0.caseInsensitiveCompare(t) != .orderedSame }
    }
    var savedHosts: [SavedHostRecord] { hosts.records.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending } }
}

/// A LAN device the user has seen before (new devices are highlighted on the next scan).
public struct KnownDeviceRecord: SyncRecord, Hashable {
    public var id: String   // IP
    public var name: String
    public var mac: String?
    public var modifiedAt: Date
    public var isDeleted: Bool
    public init(ip: String, name: String, mac: String? = nil) { id = ip; self.name = name; self.mac = mac; modifiedAt = Date(); isDeleted = false }
}

// MARK: Host input

/// Text field for a host name or IP, with saved and recent hosts one tap away.
struct HostField: View {
    let title: String
    @Binding var text: String
    var prompt = "example.com or 192.168.1.1"
    var onSubmit: () -> Void = {}
    @State private var stores = NetStores.shared
    @State private var showSave = false
    @State private var label = ""

    var body: some View {
        HStack {
            TextField(title, text: $text, prompt: Text(prompt))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .font(.body.monospaced())
                .submitLabel(.go)
                .onSubmit(onSubmit)
                .accessibilityIdentifier("net-host-field")
            Menu {
                if !stores.savedHosts.isEmpty {
                    Section("Saved") {
                        ForEach(stores.savedHosts, id: \.id) { h in
                            Button { text = h.host } label: { Label("\(h.label) · \(h.host)", systemImage: "star") }
                        }
                    }
                }
                if !stores.recentHosts.isEmpty {
                    Section("Recent") {
                        ForEach(stores.recentHosts, id: \.self) { h in Button(h) { text = h } }
                    }
                }
                Section("Examples") {
                    Button("1.1.1.1 (Cloudflare DNS)") { text = "1.1.1.1" }
                    Button("8.8.8.8 (Google DNS)") { text = "8.8.8.8" }
                    Button("apple.com") { text = "apple.com" }
                    if let gw = Interfaces.defaultGatewayV4() { Button("\(gw) (router)") { text = gw.description } }
                }
                Divider()
                Button { label = ""; showSave = true } label: { Label("Save This Host…", systemImage: "star.badge.plus") }
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                if let saved = stores.hosts.record(id: text.lowercased()) {
                    Button(role: .destructive) { stores.hosts.delete(id: saved.id) } label: { Label("Remove from Saved", systemImage: "star.slash") }
                }
                Button { if let s = Clipboard.string { text = HostResolver.cleanHost(s) } } label: { Label("Paste", systemImage: "doc.on.clipboard") }
            } label: {
                Image(systemName: "list.star").imageScale(.large)
            }
            .accessibilityLabel("Saved and recent hosts")
        }
        .alert("Save Host", isPresented: $showSave) {
            TextField("Label, e.g. Router", text: $label)
            Button("Save") { stores.hosts.upsert(SavedHostRecord(host: text.trimmingCharacters(in: .whitespaces), label: label.isEmpty ? text : label)) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(text) }
    }
}

// MARK: Result building blocks

/// A grid of big numbers (latency, speed…).
struct StatTile: Identifiable {
    var id: String { label }
    let label: String
    let value: String
    var tint: Color? = nil
}

struct StatGrid: View {
    let tiles: [StatTile]
    var columns = 3
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            ForEach(tiles) { t in
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(t.value).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(t.tint ?? .primary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Colour for a latency value.
func latencyColor(_ ms: Double?) -> Color {
    guard let ms else { return .red }
    return ms < 50 ? .green : ms < 120 ? .yellow : .orange
}

/// A row with a coloured status symbol, a title, a value and a detail line.
struct StatusRow: View {
    let status: HealthStatus
    let title: String
    var value: String = ""
    var detail: String = ""
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            statusIcon.frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).font(.body.weight(.medium))
                    Spacer()
                    Text(value).font(.callout.monospacedDigit()).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(HealthCheck.statusWord(status)), \(value). \(detail)")
    }

    @ViewBuilder private var statusIcon: some View {
        switch status {
        case .pending: Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
        case .running: ProgressView()
        case .pass: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .warn: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
        case .fail: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .info: Image(systemName: "info.circle.fill").foregroundStyle(.blue)
        case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }
}

/// A placeholder line for an empty result area.
struct HintText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).foregroundStyle(.secondary).font(.callout) }
}

/// Small "Wi-Fi + VPN" style badge for the current connection.
struct ConnectionBadge: View {
    @State private var watcher = PathWatcher.shared
    var body: some View {
        let p = watcher.path
        Label(p.summary, systemImage: p.satisfied ? (p.primary == .cellular ? "antenna.radiowaves.left.and.right" : p.primary == .wired ? "cable.connector" : "wifi") : "wifi.slash")
            .font(.caption.weight(.medium))
            .foregroundStyle(p.satisfied ? Color.secondary : Color.red)
    }
}

// MARK: Charts

struct LatencyPoint: Identifiable {
    var id: String { "\(series)-\(index)" }
    let series: String
    let index: Int
    let ms: Double?
}

/// Line chart of latency per probe; lost packets are marked at the bottom in red.
struct LatencyChart: View {
    let points: [LatencyPoint]
    var height: CGFloat = 170
    var body: some View {
        let series = Set(points.map(\.series))
        Chart {
            ForEach(points.filter { $0.ms != nil }) { p in
                LineMark(x: .value("Probe", p.index), y: .value("ms", p.ms ?? 0))
                    .foregroundStyle(by: .value("Host", p.series))
                    .interpolationMethod(.monotone)
                if series.count == 1 {
                    AreaMark(x: .value("Probe", p.index), y: .value("ms", p.ms ?? 0))
                        .foregroundStyle(.linearGradient(colors: [Color.accentColor.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                }
            }
            ForEach(points.filter { $0.ms == nil }) { p in
                PointMark(x: .value("Probe", p.index), y: .value("ms", 0))
                    .symbol(.cross).foregroundStyle(.red)
            }
        }
        .chartLegend(series.count > 1 ? .visible : .hidden)
        .chartYAxisLabel("ms")
        .frame(height: height)
        .accessibilityLabel("Latency chart")
    }
}

// MARK: Export

/// Copy, share as text and share as PDF for any report.
struct ReportExportButtons: View {
    let report: () -> NetReport
    var extraFiles: [(String, () throws -> URL)] = []
    @State private var files: [URL] = []
    @State private var error: String?

    var body: some View {
        HStack {
            Button { Clipboard.copy(report().text); Haptics.success() } label: { Label("Copy", systemImage: "doc.on.doc") }
            Menu {
                Button { export { try report().writeText() } } label: { Label("Text File", systemImage: "doc.plaintext") }
                Button { export { try ReportPDF.write(report()) } } label: { Label("PDF", systemImage: "doc.richtext") }
                ForEach(extraFiles.indices, id: \.self) { i in
                    Button { export(extraFiles[i].1) } label: { Label(extraFiles[i].0, systemImage: "tablecells") }
                }
            } label: { Label("Export", systemImage: "square.and.arrow.up") }
        }
        .buttonStyle(.bordered)
        .sheet(isPresented: Binding(get: { !files.isEmpty }, set: { if !$0 { files = [] } })) {
            ShareSheetView(items: files).presentationDetents([.medium, .large])
        }
        if let error { ErrorText(error) }
    }

    private func export(_ make: () throws -> URL) {
        do { files = [try make()]; error = nil } catch { self.error = error.localizedDescription }
    }
}

/// Writes text to a temp file for sharing.
func tempFile(_ name: String, _ text: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    try text.write(to: url, atomically: true, encoding: .utf8)
    return url
}

#if canImport(UIKit)
struct ShareSheetView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// Renders a NetReport into a simple A4 PDF.
enum ReportPDF {
    static func write(_ report: NetReport) throws -> URL {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let margin: CGFloat = 48
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(report.title.replacingOccurrences(of: "/", with: "-")).pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: page)
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 22, weight: .bold)]
        let headAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: UIColor.darkGray]
        let keyAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: UIColor.gray]
        let valAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)]
        try renderer.writePDF(to: url) { ctx in
            var y: CGFloat = margin
            func newPage() { ctx.beginPage(); y = margin }
            func ensure(_ h: CGFloat) { if y + h > page.height - margin { newPage() } }
            newPage()
            (report.title as NSString).draw(at: CGPoint(x: margin, y: y), withAttributes: titleAttrs)
            y += 32
            ("Created \(NetFormat.timestamp.string(from: report.date)) with NexUtility" as NSString).draw(at: CGPoint(x: margin, y: y), withAttributes: keyAttrs)
            y += 28
            let keyWidth: CGFloat = 150
            let valWidth = page.width - margin * 2 - keyWidth
            for s in report.sections {
                ensure(40)
                (s.title.uppercased() as NSString).draw(at: CGPoint(x: margin, y: y), withAttributes: headAttrs)
                y += 22
                for (k, v) in s.rows {
                    let vh = (v as NSString).boundingRect(with: CGSize(width: valWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], attributes: valAttrs, context: nil).height
                    let h = max(16, ceil(vh)) + 6
                    ensure(h)
                    (k as NSString).draw(in: CGRect(x: margin, y: y, width: keyWidth - 8, height: h), withAttributes: keyAttrs)
                    (v as NSString).draw(with: CGRect(x: margin + keyWidth, y: y, width: valWidth, height: h), options: [.usesLineFragmentOrigin], attributes: valAttrs, context: nil)
                    y += h
                }
                y += 14
            }
        }
        return url
    }
}
#endif

/// A QR code image for a string (Core Image).
#if canImport(UIKit)
enum QRImage {
    static func make(_ text: String, scale: CGFloat = 8) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
#endif

extension View {
    /// Shows a tool-wide hint card at the top of the input section (sideload limits, permissions).
    func netFootnote(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) { self; Text(text).font(.caption).foregroundStyle(.secondary) }
    }
}
