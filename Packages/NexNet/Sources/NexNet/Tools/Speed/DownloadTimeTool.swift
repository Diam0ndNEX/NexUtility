import SwiftUI
import NexCore
import NexUI

public enum DownloadTimeTool {
    public static let id = "network.download-time"
    public static let info = ToolInfo(
        id: id, title: "Download Time",
        subtitle: "How long a file takes to download or upload at your measured or any speed",
        symbol: "hourglass", category: .network,
        keywords: ["download time", "transfer time", "upload time", "calculator", "file size", "bandwidth calculator", "how long"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { DownloadTimeView() } }
}

public enum TransferTime {
    public enum SizeUnit: String, CaseIterable, Identifiable, Sendable { case MB, GB, TB, MiB, GiB
        public var id: String { rawValue }
        public var bytes: Double { switch self { case .MB: 1e6; case .GB: 1e9; case .TB: 1e12; case .MiB: 1_048_576; case .GiB: 1_073_741_824 } }
    }
    public enum SpeedUnit: String, CaseIterable, Identifiable, Sendable { case kbps = "kbit/s", Mbps = "Mbit/s", Gbps = "Gbit/s", MBps = "MB/s"
        public var id: String { rawValue }
        public var bitsPerSecond: Double { switch self { case .kbps: 1e3; case .Mbps: 1e6; case .Gbps: 1e9; case .MBps: 8e6 } }
    }

    /// Seconds to move `bytes` at `bps`, with `overhead` (0.06 ≈ TCP/IP + TLS) removed from the line rate.
    public static func seconds(bytes: Double, bps: Double, overhead: Double = 0.06) -> Double {
        guard bps > 0, bytes >= 0 else { return .infinity }
        return bytes * 8 / (bps * (1 - min(max(overhead, 0), 0.9)))
    }
}

struct DownloadTimeView: View {
    struct Preset { let name: String; let gb: Double }
    static let presets = [Preset(name: "Photo", gb: 0.004), Preset(name: "Song", gb: 0.008), Preset(name: "1 h HD video", gb: 3),
                          Preset(name: "iOS update", gb: 7), Preset(name: "Game", gb: 80)]
    @State private var size = 4.0
    @State private var sizeUnit: TransferTime.SizeUnit = .GB
    @State private var speed = 100.0
    @State private var speedUnit: TransferTime.SpeedUnit = .Mbps
    @State private var overhead = true
    @State private var stores = NetStores.shared

    private var last: SpeedTestResult? { stores.speedTests.records.map(\.result).max { $0.date < $1.date } }
    private var bytes: Double { size * sizeUnit.bytes }
    private var bps: Double { speed * speedUnit.bitsPerSecond }

    var body: some View {
        ToolScreen {
            HStack {
                TextField("Size", value: $size, format: .number).keyboardType(.decimalPad).font(.title3.monospacedDigit())
                Picker("", selection: $sizeUnit) { ForEach(TransferTime.SizeUnit.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize()
            }
            HStack {
                ForEach(Self.presets, id: \.name) { item in
                    Button(item.name) { size = item.gb; sizeUnit = .GB }.buttonStyle(.bordered).controlSize(.mini)
                }
            }
            HStack {
                TextField("Speed", value: $speed, format: .number).keyboardType(.decimalPad).font(.title3.monospacedDigit())
                Picker("", selection: $speedUnit) { ForEach(TransferTime.SpeedUnit.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize()
            }
            if let r = last {
                HStack {
                    if let d = r.downloadBps { Button("Use my download (\(NetFormat.speed(d)))") { speed = (d / 1e6 * 10).rounded() / 10; speedUnit = .Mbps }.buttonStyle(.bordered).controlSize(.small) }
                    if let u = r.uploadBps { Button("Upload (\(NetFormat.speed(u)))") { speed = (u / 1e6 * 10).rounded() / 10; speedUnit = .Mbps }.buttonStyle(.bordered).controlSize(.small) }
                }
            }
            Toggle("Include protocol overhead (≈6 %)", isOn: $overhead)
        } result: {
            let t = TransferTime.seconds(bytes: bytes, bps: bps, overhead: overhead ? 0.06 : 0)
            Text(t.isFinite ? NetFormat.duration(t) : "–").font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
            Text("\(NetFormat.bytes(Int64(min(bytes, 9e18)))) at \(NetFormat.speed(bps))").foregroundStyle(.secondary)
            Divider()
            Text("At other speeds").font(.subheadline.weight(.semibold))
            ForEach([10.0, 50, 100, 250, 500, 1000], id: \.self) { mbps in
                HStack {
                    Text(NetFormat.speed(mbps * 1e6)).font(.callout.monospacedDigit())
                    Spacer()
                    Text(NetFormat.duration(TransferTime.seconds(bytes: bytes, bps: mbps * 1e6, overhead: overhead ? 0.06 : 0))).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }
}
