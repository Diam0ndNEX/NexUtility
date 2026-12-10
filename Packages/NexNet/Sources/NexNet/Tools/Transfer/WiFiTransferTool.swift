import SwiftUI
import NexCore
import NexUI
#if canImport(UIKit)
import UIKit
#endif

public enum WiFiTransferTool {
    public static let id = "network.wifi-transfer"
    public static let info = ToolInfo(
        id: id, title: "Wi-Fi Transfer",
        subtitle: "Share files with any browser on your network: upload, download, folders as zip, WebDAV drive",
        symbol: "arrow.up.arrow.down.circle", category: .network,
        keywords: ["wifi transfer", "web server", "file server", "upload", "download", "share files", "pc", "mac", "windows", "browser",
                   "webdav", "network drive", "http server", "airdrop alternative", "local server"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { WiFiTransferView() } }
}

@MainActor
@Observable
final class TransferServerModel {
    static let shared = TransferServerModel()
    var server: FileServer?
    var url: String?
    var log: [TransferLogEntry] = []
    var error: String?
    var startedAt: Date?
    var folderName = "NexUtility (Files app)"
    @ObservationIgnored private var idleTimer: Timer?
    @ObservationIgnored private var scopedURL: URL?
    #if canImport(UIKit)
    @ObservationIgnored private var bgTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    var running: Bool { server != nil }

    func start(root: URL, options: FileServerOptions, scoped: Bool) async {
        stop()
        error = nil
        if scoped { _ = root.startAccessingSecurityScopedResource(); scopedURL = root }
        let s = FileServer(root: root, options: options)
        s.onLog = { entry in Task { @MainActor in TransferServerModel.shared.log.insert(entry, at: 0) } }
        s.onStateChange = { msg in Task { @MainActor in TransferServerModel.shared.error = msg } }
        do {
            let port = try await s.start()
            server = s
            startedAt = Date()
            if let ip = Interfaces.wifiIPv4()?.address {
                url = "http://\(ip):\(port)"
            } else {
                url = nil
                error = "Not on Wi-Fi: other devices can't reach this server. Join Wi-Fi or turn on Personal Hotspot."
            }
            #if canImport(UIKit)
            if options.keepAwake { UIApplication.shared.isIdleTimerDisabled = true }
            #endif
            let limit = TimeInterval(options.idleMinutes * 60)
            if limit > 0 {
                idleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
                    Task { @MainActor in
                        guard let s = TransferServerModel.shared.server else { return }
                        if s.idleSeconds > limit && s.activeConnections == 0 {
                            TransferServerModel.shared.stop()
                            TransferServerModel.shared.error = "Stopped after \(options.idleMinutes) minutes without activity."
                        }
                    }
                }
            }
        } catch {
            self.error = "Couldn't start the server: \(error.localizedDescription)"
            if scoped { root.stopAccessingSecurityScopedResource(); scopedURL = nil }
        }
    }

    func stop() {
        if let s = server, let started = startedAt {
            let up = log.filter { $0.action == "Uploaded" }.count, down = log.filter { $0.action == "Downloaded" }.count
            NetHistory.add(WiFiTransferTool.id, title: "Wi-Fi Transfer", summary: "\(up) uploaded, \(down) downloaded", started: started)
            s.stop()
        }
        server = nil; url = nil; startedAt = nil
        idleTimer?.invalidate(); idleTimer = nil
        scopedURL?.stopAccessingSecurityScopedResource(); scopedURL = nil
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = false
        endBackground()
        #endif
    }

    #if canImport(UIKit)
    /// iOS suspends the app shortly after it leaves the screen; ask for the usual grace period so a running
    /// transfer can finish.
    func enteredBackground() {
        guard running, bgTask == .invalid else { return }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "Wi-Fi Transfer") { [weak self] in Task { @MainActor in self?.endBackground() } }
    }
    func endBackground() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }
    #endif
}

struct WiFiTransferView: View {
    @State private var model = TransferServerModel.shared
    @AppStorage("net.transfer.port") private var port = 8080
    @AppStorage("net.transfer.readOnly") private var readOnly = false
    @AppStorage("net.transfer.usePin") private var usePin = true
    @AppStorage("net.transfer.webdav") private var webDAV = true
    @AppStorage("net.transfer.idle") private var idle = 15
    @AppStorage("net.transfer.awake") private var keepAwake = true
    @State private var pin = String(format: "%04d", Int.random(in: 0...9999))
    @State private var folder: URL?
    @State private var picking = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ToolScreen(runTitle: model.running ? "Running" : "Start Server", canRun: !model.running, run: { await start() }) {
            LabeledContent("Shared folder", value: folder?.lastPathComponent ?? "NexUtility (Files app)")
            HStack {
                Button { picking = true } label: { Label("Choose Folder…", systemImage: "folder") }
                if folder != nil { Button("Use App Folder") { folder = nil } }
            }
            .disabled(model.running)
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { r in if case .success(let u) = r { folder = u } }
        } options: {
            Toggle("Require PIN", isOn: $usePin)
            if usePin {
                HStack { Text("PIN"); Spacer(); Text(pin).font(.body.monospacedDigit().bold()); Button("New") { pin = String(format: "%04d", Int.random(in: 0...9999)) } }
            }
            Toggle("Read-Only", isOn: $readOnly)
            Toggle("WebDAV (mount as a drive)", isOn: $webDAV)
            Stepper("Port: \(port)", value: $port, in: 1024...65000)
            Picker("Stop When Idle", selection: $idle) { Text("Never").tag(0); Text("5 min").tag(5); Text("15 min").tag(15); Text("30 min").tag(30); Text("1 hour").tag(60) }
            Toggle("Keep Screen Awake", isOn: $keepAwake)
        } result: {
            if let e = model.error { ErrorText(e) }
            if model.running {
                running
            } else {
                HintText("Starts a small web server on this device. Open the address it shows in any browser on the same Wi-Fi to upload and download files.")
                Label("iOS pauses the server when NexUtility leaves the screen, so keep it open during transfers.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(false)
        .onChange(of: phase) {
            #if canImport(UIKit)
            if phase == .background { model.enteredBackground() } else if phase == .active { model.endBackground() }
            #endif
        }
    }

    @ViewBuilder private var running: some View {
        if let url = model.url {
            VStack(spacing: 10) {
                #if canImport(UIKit)
                if let img = QRImage.make(url) {
                    Image(uiImage: img).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 200)
                        .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel("QR code for \(url)")
                }
                #endif
                Text(url).font(.title3.monospaced().bold()).textSelection(.enabled)
                if usePin { Text("PIN \(pin)").font(.headline.monospacedDigit()) }
                if webDAV { Text("Drive: \(url)/dav/  (user any, password = PIN)").font(.caption.monospaced()).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                HStack {
                    CopyButton(url, title: "Copy Address")
                    Button(role: .destructive) { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
        } else {
            Button(role: .destructive) { model.stop() } label: { Label("Stop Server", systemImage: "stop.fill") }
        }
        Label("Keep NexUtility open while transferring.", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
        if !model.log.isEmpty {
            Text("Activity").font(.subheadline.weight(.semibold))
            ForEach(model.log.prefix(100)) { e in
                HStack {
                    Image(systemName: e.action == "Uploaded" ? "arrow.up.circle" : e.action == "Downloaded" ? "arrow.down.circle" : "pencil.circle")
                        .foregroundStyle(e.action == "Uploaded" ? .green : .accentColor)
                    VStack(alignment: .leading) {
                        Text(e.name).font(.callout).lineLimit(1)
                        Text("\(e.action) · \(e.client) · \(e.date.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if e.bytes > 0 { Text(NetFormat.bytes(e.bytes)).font(.caption.monospacedDigit()) }
                }
            }
        }
    }

    private func start() async {
        var o = FileServerOptions()
        o.port = UInt16(clamping: port); o.readOnly = readOnly; o.pin = usePin ? pin : ""; o.webDAV = webDAV; o.idleMinutes = idle; o.keepAwake = keepAwake
        await model.start(root: folder ?? NexPaths.documents, options: o, scoped: folder != nil)
    }
}
