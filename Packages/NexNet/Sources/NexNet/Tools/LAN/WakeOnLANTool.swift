import SwiftUI
import NexCore
import NexUI

public enum WakeOnLANTool {
    public static let id = "network.wake-on-lan"
    public static let info = ToolInfo(
        id: id, title: "Wake-on-LAN",
        subtitle: "Turns on a computer or NAS on your network with a magic packet",
        symbol: "power.circle", category: .network,
        keywords: ["wake on lan", "wol", "magic packet", "turn on pc", "wake computer", "remote power on", "mac address"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { WakeOnLANView() } }
}

struct WakeOnLANView: View {
    @AppStorage("net.wol.mac") private var mac = ""
    @AppStorage("net.wol.ip") private var ip = ""
    @AppStorage("net.wol.port") private var port = 9
    @State private var password = ""
    @State private var log: [String] = []
    @State private var error: String?
    @State private var stores = NetStores.shared

    var body: some View {
        ToolScreen(runTitle: "Send Magic Packet", canRun: WakeOnLAN.parseMAC(mac) != nil, run: { send() }) {
            TextField("MAC address, e.g. AA:BB:CC:DD:EE:FF", text: $mac).font(.body.monospaced()).textInputAutocapitalization(.characters).autocorrectionDisabled()
            if !mac.isEmpty && WakeOnLAN.parseMAC(mac) == nil { Text("That isn't a MAC address yet (12 hex digits).").font(.caption).foregroundStyle(.orange) }
            let saved = stores.knownDevices.records.filter { $0.mac != nil }
            if !saved.isEmpty {
                Menu {
                    ForEach(saved, id: \.id) { d in Button("\(d.name) · \(d.mac ?? "")") { mac = d.mac ?? ""; ip = d.id } }
                } label: { Label("Saved Devices", systemImage: "list.bullet") }
            }
        } options: {
            TextField("Device IP (optional)", text: $ip).keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
            Picker("Port", selection: $port) { Text("9").tag(9); Text("7").tag(7); Text("0").tag(0) }
            SecureField("SecureOn password (optional)", text: $password)
            Text("The packet goes to the network's broadcast address and, if given, straight to the device's IP. The device must have Wake-on-LAN turned on and usually be wired.").font(.caption).foregroundStyle(.secondary)
        } result: {
            if let error { ErrorText(error) }
            ForEach(log, id: \.self) { Label($0, systemImage: "paperplane").font(.callout) }
            if log.isEmpty && error == nil { HintText("Find the MAC address in the computer's network settings or in your router's device list.") }
        }
    }

    private func send() {
        error = nil
        guard let m = WakeOnLAN.parseMAC(mac) else { return }
        let pw = password.isEmpty ? nil : (WakeOnLAN.parseMAC(password) ?? Array(password.utf8.prefix(6)))
        do {
            log = try WakeOnLAN.send(mac: m, port: UInt16(clamping: port), target: ip, password: pw)
            Haptics.success()
            NetHistory.add(WakeOnLANTool.id, title: WakeOnLAN.formatMAC(m), summary: "Magic packet sent", started: Date())
        } catch {
            self.error = error.localizedDescription
            Haptics.error()
        }
    }
}
