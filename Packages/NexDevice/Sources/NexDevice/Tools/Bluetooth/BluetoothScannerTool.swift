import SwiftUI
import CoreBluetooth
import NexCore
import NexUI

/// Device › Bluetooth Scanner.
public enum BluetoothScannerTool {
    public static let id = "device.bluetooth"
    public static let info = ToolInfo(
        id: id, title: "Bluetooth Scanner",
        subtitle: "Finds nearby Bluetooth Low Energy devices with signal strength, maker and services",
        symbol: "dot.radiowaves.left.and.right", category: .device,
        keywords: ["bluetooth", "ble", "low energy", "beacon", "rssi", "signal", "scanner", "nearby devices", "airtag", "tracker"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { BluetoothScannerView() } }
}

public enum BLECompany {
    /// A few common Bluetooth SIG company identifiers (little-endian first two bytes of manufacturer data).
    static let names: [UInt16: String] = [
        0x004C: "Apple", 0x0006: "Microsoft", 0x0075: "Samsung", 0x00E0: "Google", 0x0087: "Garmin",
        0x0157: "Huami (Amazfit)", 0x038F: "Xiaomi", 0x0059: "Nordic Semiconductor", 0x000F: "Broadcom",
        0x0171: "Amazon", 0x02E5: "Espressif", 0x0499: "Ruuvi", 0x01DA: "Logitech", 0x0310: "SGL Italia",
        0x0822: "Adafruit", 0x05A7: "Sonos", 0x009E: "Bose", 0x012D: "Sony", 0x00D2: "Dialog Semiconductor",
        0x0131: "Cypress", 0x0002: "Intel", 0x001D: "Qualcomm",
    ]

    public static func companyID(from data: Data?) -> UInt16? {
        guard let data, data.count >= 2 else { return nil }
        return UInt16(data[data.startIndex]) | (UInt16(data[data.startIndex + 1]) << 8)
    }

    public static func name(from data: Data?) -> String? {
        guard let id = companyID(from: data) else { return nil }
        return names[id] ?? String(format: "Company 0x%04X", id)
    }

    /// Very rough distance from RSSI and the 1 m power (log-distance model, n = 2).
    public static func roughDistance(rssi: Int, txPower: Int?) -> Double? {
        guard rssi < 0, rssi > -127 else { return nil }
        let measured = Double(txPower.map { $0 - 41 } ?? -59)
        return pow(10, (measured - Double(rssi)) / 20)
    }
}

struct BLEDevice: Identifiable, Equatable {
    let id: UUID
    var name: String?
    var rssi: Int
    var maker: String?
    var services: [String]
    var connectable: Bool
    var txPower: Int?
    var lastSeen: Date
    var seenCount: Int
}

@MainActor
@Observable
final class BLEScanner: NSObject, CBCentralManagerDelegate {
    @ObservationIgnored private var central: CBCentralManager?
    var state: CBManagerState = .unknown
    var devices: [UUID: BLEDevice] = [:]
    var scanning = false

    var authorization: CBManagerAuthorization { CBManager.authorization }

    func start() {
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
        else if central?.state == .poweredOn { scan() }
    }

    func stop() {
        central?.stopScan()
        scanning = false
    }

    private func scan() {
        central?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        scanning = true
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            state = central.state
            if central.state == .poweredOn { scan() } else { scanning = false }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = peripheral.identifier
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let maker = BLECompany.name(from: advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.description)
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? false
        let tx = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue
        let rssi = RSSI.intValue
        MainActor.assumeIsolated {
            guard rssi < 0 else { return }   // 127 = unavailable
            var d = devices[id] ?? BLEDevice(id: id, name: nil, rssi: rssi, maker: nil, services: [], connectable: false, txPower: nil, lastSeen: Date(), seenCount: 0)
            d.name = name ?? d.name
            d.rssi = d.seenCount == 0 ? rssi : Int((Double(d.rssi) * 0.7 + Double(rssi) * 0.3).rounded())
            d.maker = maker ?? d.maker
            if !services.isEmpty { d.services = services }
            d.connectable = connectable
            d.txPower = tx ?? d.txPower
            d.lastSeen = Date()
            d.seenCount += 1
            devices[id] = d
        }
    }
}

struct BluetoothScannerView: View {
    @State private var scanner = BLEScanner()
    @State private var filter = ""
    @State private var namedOnly = false
    @State private var now = Date()

    private var list: [BLEDevice] {
        scanner.devices.values
            .filter { now.timeIntervalSince($0.lastSeen) < 30 }
            .filter { !namedOnly || $0.name != nil }
            .filter { filter.isEmpty || ($0.name ?? "").localizedCaseInsensitiveContains(filter) || ($0.maker ?? "").localizedCaseInsensitiveContains(filter) }
            .sorted { $0.rssi > $1.rssi }
    }

    var body: some View {
        DevicePage {
            status
            if scanner.state == .poweredOn {
                HStack {
                    TextField("Filter by name or maker", text: $filter).textFieldStyle(.roundedBorder)
                    Toggle("Named only", isOn: $namedOnly).toggleStyle(.button)
                }
                if list.isEmpty {
                    ProgressView("Scanning…").frame(maxWidth: .infinity).padding()
                }
                LazyVStack(spacing: 8) {
                    ForEach(list) { d in row(d) }
                }
            }
            Text("iOS only lets apps see Bluetooth Low Energy devices. Classic devices (older speakers, car kits) don't appear; the Audio Route tool shows the one playing sound. Device names and addresses are randomized by many phones for privacy.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .verdictBar(BluetoothScannerTool.id, note: scanner.devices.isEmpty ? "" : "\(scanner.devices.count) devices found")
        .onAppear { if !DemoMode.isActive { scanner.start() } }
        .onDisappear { scanner.stop() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { now = $0 }
    }

    @ViewBuilder private var status: some View {
        switch scanner.state {
        case .poweredOn:
            Label("\(list.count) devices nearby", systemImage: "dot.radiowaves.left.and.right")
                .font(.headline).symbolEffect(.variableColor.iterative, isActive: scanner.scanning)
        case .poweredOff:
            UnavailableNote(title: "Bluetooth is off", reason: "Turn it on in Control Center or Settings › Bluetooth.", symbol: "bluetooth")
        case .unauthorized:
            UnavailableNote(title: "Bluetooth access is off", reason: "Allow it in Settings › Privacy & Security › Bluetooth › NexUtility.", symbol: "hand.raised")
        case .unsupported:
            UnavailableNote(title: "Bluetooth isn't supported here", reason: DeviceCatalog.isSimulator ? "The Simulator has no Bluetooth radio." : "This device reports no Bluetooth Low Energy support.", symbol: "nosign")
        default:
            Label(DemoMode.isActive ? "Bluetooth scanning starts when you open this tool." : "Starting Bluetooth…", systemImage: "hourglass").foregroundStyle(.secondary)
        }
    }

    private func row(_ d: BLEDevice) -> some View {
        HStack(spacing: 12) {
            SignalBars(rssi: d.rssi).frame(width: 28, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name ?? "Unnamed device").font(.subheadline.weight(.semibold)).foregroundStyle(d.name == nil ? .secondary : .primary)
                Text([d.maker, d.connectable ? "Connectable" : nil, d.services.isEmpty ? nil : "\(d.services.count) service\(d.services.count == 1 ? "" : "s")"]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(d.rssi) dBm").font(.callout.monospacedDigit())
                if let m = BLECompany.roughDistance(rssi: d.rssi, txPower: d.txPower) {
                    Text(m < 1 ? "< 1 m" : String(format: "~%.0f m", m)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct SignalBars: View {
    let rssi: Int
    private var level: Int {
        switch rssi {
        case (-60)...: 4
        case (-70)...: 3
        case (-80)...: 2
        case (-90)...: 1
        default: 0
        }
    }
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(i < level ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(height: CGFloat(i + 1) * 5)
            }
        }
        .accessibilityHidden(true)
    }
}
