import SwiftUI
import Network
import NetworkExtension
import CoreLocation
import CoreNFC
import Security
import UIKit
import os
import NexCore
import NexUI

/// Settings › Capability Check: shows what survived Flarestore signing on this device, so the sync design
/// (iCloud container vs iCloud Drive folder) and the extensions can be chosen from facts.
/// "Copy Report" gives one text block to paste back to Claude.
struct CapabilityCheckView: View {
    @State private var probe = CapabilityProbe()
    @State private var pickingFolder = false

    var body: some View {
        List {
            Section {
                Text("Run every test, then tap Copy Report and paste it into the NexUtility thread.")
                    .font(.callout)
                Button { Task { await probe.runAll() } } label: {
                    Label(probe.running ? "Testing…" : "Run All Tests", systemImage: "play.fill")
                }
                .disabled(probe.running)
                CopyButton(probe.report, title: "Copy Report")
            }
            Section("Summary") {
                ForEach(probe.summary, id: \.0) { item in
                    CapabilityRow(result: .init(section: .signing, name: item.0, status: item.1, detail: item.2))
                }
            }
            ForEach(CapabilityProbe.Section.allCases, id: \.self) { section in
                let rows = probe.results.filter { $0.section == section }
                if !rows.isEmpty {
                    Section(section.rawValue) {
                        ForEach(rows) { r in CapabilityRow(result: r) }
                        if section == .iCloud {
                            Button("Test an iCloud Drive Folder…") { pickingFolder = true }
                        }
                    }
                }
            }
        }
        .navigationTitle("Capability Check")
        .onAppear { probe.runInstant() }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { probe.testFolder(url) }
        }
    }
}

struct CapabilityRow: View {
    let result: CapabilityProbe.Result
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: result.status.symbol).foregroundStyle(result.status.color).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.name).font(.subheadline.weight(.medium))
                if !result.detail.isEmpty {
                    Text(result.detail).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
    }
}

@MainActor
@Observable
final class CapabilityProbe: NSObject {
    enum Section: String, CaseIterable { case signing = "Signing", entitlements = "Entitlements in the App",
                                         appGroup = "App Group", extensions = "Extensions", iCloud = "iCloud",
                                         network = "Network", hardware = "Hardware", device = "Device" }
    enum Status {
        case ok, warn, fail, info
        var symbol: String {
            switch self {
            case .ok: "checkmark.circle.fill"
            case .warn: "exclamationmark.triangle.fill"
            case .fail: "xmark.circle.fill"
            case .info: "info.circle"
            }
        }
        var color: Color {
            switch self {
            case .ok: .green
            case .warn: .orange
            case .fail: .red
            case .info: .secondary
            }
        }
        var tag: String {
            switch self {
            case .ok: "OK"
            case .warn: "WARN"
            case .fail: "FAIL"
            case .info: "INFO"
            }
        }
    }
    struct Result: Identifiable {
        let id = UUID()
        let section: Section
        let name: String
        let status: Status
        let detail: String
    }

    private(set) var results: [Result] = []
    private(set) var running = false
    @ObservationIgnored private var location: CLLocationManager?
    @ObservationIgnored private var locationContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var nfcSession: NFCNDEFReaderSession?
    @ObservationIgnored private var nfcContinuation: CheckedContinuation<String, Never>?

    /// The answers that decide the design, from the detailed rows below.
    var summary: [(String, Status, String)] {
        func has(_ key: String) -> Bool { Entitlements.value(key) != nil }
        func row(_ section: Section, _ name: String) -> Result? { results.first { $0.section == section && $0.name == name } }
        var out: [(String, Status, String)] = []
        let group = AppGroup.container != nil && AppGroup.probeWritable()
        out.append(("App Group (widget favorites, share sheet)", group ? .ok : .fail, group ? "works" : "not available"))
        let exts = results.filter { $0.section == .extensions }
        out.append(("Extensions signed", exts.isEmpty ? .warn : (exts.allSatisfy { $0.status == .ok } ? .ok : .fail),
                    exts.isEmpty ? "none found" : "\(exts.filter { $0.status == .ok }.count) of \(exts.count)"))
        let cloud = row(.iCloud, "iCloud container")
        out.append(("iCloud container (sync plan B)", cloud?.status ?? (has("com.apple.developer.icloud-container-identifiers") ? .info : .fail),
                    cloud?.detail ?? (has("com.apple.developer.icloud-container-identifiers") ? "run all tests" : "entitlement missing")))
        let folder = row(.iCloud, "Picked folder (sync plan A)")
        out.append(("iCloud Drive folder (sync plan A)", folder?.status ?? .info, folder?.detail ?? "tap Test an iCloud Drive Folder"))
        for (name, section, key) in [("Wi-Fi name", Section.network, "Wi-Fi info (SSID)"),
                                     ("Multicast (LAN scan)", .network, "Multicast (LAN scan, Bonjour)"),
                                     ("NFC", .hardware, "NFC reading")] {
            let r = row(section, key)
            out.append((name, r?.status ?? .info, r?.detail ?? "run all tests"))
        }
        return out
    }

    var report: String {
        var lines = ["NexUtility capability report"] + summary.map { "\($0.1.tag) \($0.0): \($0.2)" } + ["", "Version \(AppInfo.versionLine), bundle \(Bundle.main.bundleIdentifier ?? "?")",
                     "Device \(DeviceModel.identifier), iOS \(UIDevice.current.systemVersion)", ""]
        for section in Section.allCases {
            let rows = results.filter { $0.section == section }
            guard !rows.isEmpty else { continue }
            lines.append("[\(section.rawValue)]")
            for r in rows { lines.append("\(r.status.tag) \(r.name)\(r.detail.isEmpty ? "" : ": \(r.detail)")") }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private func add(_ section: Section, _ name: String, _ status: Status, _ detail: String = "") {
        results.removeAll { $0.section == section && $0.name == name }
        results.append(Result(section: section, name: name, status: status, detail: detail))
    }

    // MARK: Instant checks

    func runInstant() {
        signing()
        entitlements()
        appGroup()
        extensions()
        iCloudInstant()
        device()
    }

    func runAll() async {
        running = true
        defer { running = false }
        runInstant()
        await iCloudContainer()
        await multicast()
        await wifi()
        keychain()
        await nfc()
    }

    private func signing() {
        guard let p = ProvisioningProfile.load() else {
            add(.signing, "Embedded profile", .warn, "none (unsigned build or simulator)")
            return
        }
        add(.signing, "Profile", .info, "\(p.name), team \(p.teamName) (\(p.teamID))")
        add(.signing, "App ID", .info, p.appIDName)
        if let exp = p.expiration {
            let days = Int(exp.timeIntervalSinceNow / 86400)
            add(.signing, "Expires", days > 7 ? .ok : .warn, "\(exp.formatted(date: .abbreviated, time: .omitted)) (\(days) days)")
        }
        add(.signing, "Type", .info, p.isDevelopment ? "development (get-task-allow)" : "distribution/ad hoc, \(p.deviceCount) devices")
        for key in p.entitlementKeys {
            add(.signing, "Profile grants \(key)", .info, p.entitlementsDescription[key] ?? "")
        }
    }

    private func entitlements() {
        for key in Entitlements.watched {
            if let v = Entitlements.value(key) {
                add(.entitlements, key, .ok, ProvisioningProfile.describeAny(v))
            } else {
                add(.entitlements, key, .fail, "missing")
            }
        }
    }

    private func appGroup() {
        let id = Entitlements.discoverAppGroup()
        guard let id else { add(.appGroup, "Identifier", .fail, "none"); return }
        AppGroup.identifier = id
        add(.appGroup, "Identifier", .info, id)
        if let url = AppGroup.container {
            add(.appGroup, "Container", .ok, url.lastPathComponent)
            add(.appGroup, "Write and read", AppGroup.probeWritable() ? .ok : .fail)
            for (name, file) in [("Widget", "heartbeat-widget.json"), ("Share extension", "heartbeat-share.json")] {
                if let data = try? Data(contentsOf: url.appendingPathComponent(file)),
                   let date = try? NexJSON.decoder.decode(Date.self, from: data) {
                    add(.appGroup, "\(name) shared data", .ok, "last ran \(date.formatted())")
                } else {
                    add(.appGroup, "\(name) shared data", .warn, "not seen yet: add the widget / share something to NexUtility, then test again")
                }
            }
        } else {
            add(.appGroup, "Container", .fail, "not available: widget favorites and share-extension handoff fall back")
        }
    }

    private func extensions() {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              let items = try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil) else {
            add(.extensions, "PlugIns", .fail, "none in the app"); return
        }
        for appex in items where appex.pathExtension == "appex" {
            let bundle = Bundle(url: appex)
            let id = bundle?.bundleIdentifier ?? "?"
            let profile = ProvisioningProfile.load(from: appex)
            let signed = FileManager.default.fileExists(atPath: appex.appendingPathComponent("_CodeSignature").path)
            add(.extensions, appex.deletingPathExtension().lastPathComponent, signed ? .ok : .fail,
                "\(id); signed: \(signed ? "yes" : "no"); profile: \(profile?.name ?? "none")"
                + (profile.map { "; grants: \($0.entitlementKeys.joined(separator: ", "))" } ?? ""))
        }
    }

    private func iCloudInstant() {
        let token = FileManager.default.ubiquityIdentityToken
        add(.iCloud, "Signed in to iCloud (for this app)", token != nil ? .ok : .fail,
            token != nil ? "identity token present" : "no token: missing iCloud entitlement or iCloud Drive off")
    }

    private func iCloudContainer() async {
        let url = await Task.detached { FileManager.default.url(forUbiquityContainerIdentifier: nil) }.value
        guard let url else { add(.iCloud, "iCloud container", .fail, "not available (plan A: iCloud Drive folder)"); return }
        let docs = url.appendingPathComponent("Documents", isDirectory: true)
        let test = docs.appendingPathComponent(".nexutility-probe")
        let ok: Bool = await Task.detached {
            do {
                try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
                try Data("ok".utf8).write(to: test)
                defer { try? FileManager.default.removeItem(at: test) }
                return (try? Data(contentsOf: test)) == Data("ok".utf8)
            } catch { return false }
        }.value
        add(.iCloud, "iCloud container", ok ? .ok : .warn, "\(url.lastPathComponent), write \(ok ? "works" : "failed")")
    }

    func testFolder(_ url: URL) {
        let ok = SecurityScoped.access(url) { () -> Bool in
            let test = url.appendingPathComponent(".nexutility-probe")
            do {
                try Data("ok".utf8).write(to: test)
                defer { try? FileManager.default.removeItem(at: test) }
                let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                var stale = false
                let again = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
                return (try? Data(contentsOf: test)) == Data("ok".utf8) && again.path == url.path
            } catch { return false }
        }
        add(.iCloud, "Picked folder (sync plan A)", ok ? .ok : .fail, "\(url.lastPathComponent): write + bookmark \(ok ? "work" : "failed")")
    }

    private func multicast() async {
        let result: String = await withCheckedContinuation { cont in
            guard let group = try? NWMulticastGroup(for: [.hostPort(host: "224.0.0.251", port: 5353)]) else {
                cont.resume(returning: "could not create group"); return
            }
            let connection = NWConnectionGroup(with: group, using: .udp)
            let once = OnceFlag()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.set() { connection.cancel(); cont.resume(returning: "ready") }
                case .failed(let e): if once.set() { connection.cancel(); cont.resume(returning: "failed: \(e)") }
                case .waiting(let e): if once.set() { connection.cancel(); cont.resume(returning: "waiting: \(e)") }
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) {
                if once.set() { connection.cancel(); cont.resume(returning: "timed out") }
            }
        }
        add(.network, "Multicast (LAN scan, Bonjour)", result == "ready" ? .ok : .fail, result)
    }

    private func wifi() async {
        if location == nil {
            let m = CLLocationManager()
            m.delegate = self
            location = m
        }
        if location?.authorizationStatus == .notDetermined {
            await withCheckedContinuation { cont in
                locationContinuation = cont
                location?.requestWhenInUseAuthorization()
            }
        }
        let auth = location?.authorizationStatus
        let authText = (auth == .authorizedWhenInUse || auth == .authorizedAlways) ? "location allowed" : "location not allowed"
        let network = await NEHotspotNetwork.fetchCurrent()
        if let network {
            add(.network, "Wi-Fi info (SSID)", .ok, "\(network.ssid) (\(authText))")
        } else {
            add(.network, "Wi-Fi info (SSID)", .fail, "no SSID (\(authText); needs wifi-info entitlement and Wi-Fi on)")
        }
    }

    private func keychain() {
        let service = "com.nexutility.probe"
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: "probe"]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data("ok".utf8)
        let status = SecItemAdd(add as CFDictionary, nil)
        var query = base
        query[kSecReturnData as String] = true
        var out: CFTypeRef?
        let read = SecItemCopyMatching(query as CFDictionary, &out)
        SecItemDelete(base as CFDictionary)
        let ok = status == errSecSuccess && read == errSecSuccess && (out as? Data) == Data("ok".utf8)
        self.add(.device, "Keychain", ok ? .ok : .fail, "add \(status), read \(read)")
    }

    private func nfc() async {
        guard NFCNDEFReaderSession.readingAvailable else {
            add(.hardware, "NFC reading", .fail, "readingAvailable = false"); return
        }
        let result: String = await withCheckedContinuation { cont in
            nfcContinuation = cont
            let session = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: true)
            session.alertMessage = "NexUtility NFC test: hold near a tag, or tap Cancel."
            nfcSession = session
            session.begin()
        }
        nfcSession = nil
        let ok = result.contains("cancel") || result.contains("read") || result.contains("timeout")
        add(.hardware, "NFC reading", ok ? .ok : .fail, result)
    }

    private func device() {
        add(.device, "Model", .info, "\(DeviceModel.identifier), \(ProcessInfo.processInfo.processorCount) cores")
        add(.device, "RAM", .info, ByteFormat.string(Int64(ProcessInfo.processInfo.physicalMemory)))
        let avail = os_proc_available_memory()
        add(.device, "Memory this app may use", avail > 3_000_000_000 ? .ok : .info, ByteFormat.string(Int64(avail)))
        if let free = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
            add(.device, "Free storage", .info, ByteFormat.string(free))
        }
        add(.device, "Tools registered", ToolRegistry.shared.problems.isEmpty ? .ok : .warn,
            "\(ToolRegistry.shared.all.count) tools, \(ToolRegistry.shared.problems.count) problems")
    }
}

extension CapabilityProbe: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if manager.authorizationStatus != .notDetermined, let c = self.locationContinuation {
                self.locationContinuation = nil
                c.resume()
            }
        }
    }
}

extension CapabilityProbe: NFCNDEFReaderSessionDelegate {
    nonisolated func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        let text: String
        if let e = error as? NFCReaderError {
            switch e.code {
            case .readerSessionInvalidationErrorUserCanceled: text = "session started (user cancelled)"
            case .readerSessionInvalidationErrorFirstNDEFTagRead: text = "session started (tag read)"
            case .readerSessionInvalidationErrorSessionTimeout: text = "session started (timeout)"
            default: text = "error \(e.code.rawValue): \(e.localizedDescription)"
            }
        } else {
            text = error.localizedDescription
        }
        Task { @MainActor in
            self.nfcContinuation?.resume(returning: text)
            self.nfcContinuation = nil
        }
    }

    nonisolated func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {}
}

/// Thread-safe "only once" flag for continuations resumed from callbacks.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func set() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

enum DeviceModel {
    static var identifier: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { buf in
            String(decoding: buf.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
