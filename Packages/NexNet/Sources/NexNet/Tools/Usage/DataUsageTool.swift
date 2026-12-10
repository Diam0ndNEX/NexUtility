import SwiftUI
import Charts
import NexCore
import NexUI

public enum DataUsageTool {
    public static let id = "network.data-usage"
    public static let info = ToolInfo(
        id: id, title: "Data Usage",
        subtitle: "Wi-Fi and cellular data since the last restart, plus a live meter while the app is open",
        symbol: "chart.bar.xaxis", category: .network,
        keywords: ["data usage", "cellular data", "mobile data", "traffic", "bandwidth monitor", "bytes", "wifi usage", "network meter", "throughput"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { DataUsageView() } }
}

struct DataUsageView: View {
    @State private var snapshot = DataUsageSnapshot()
    @State private var session: DataUsageSession?
    @State private var rates: [(Date, Double, Double)] = []
    @State private var timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var body: some View {
        ToolScreen {
            LabeledContent("Since restart", value: NetFormat.duration(uptime))
            Text("iOS counts bytes per interface since the device last started. It doesn't keep per-app or per-month totals for other apps; Settings › Cellular has those.")
                .font(.caption).foregroundStyle(.secondary)
        } result: {
            if snapshot.isAllZero && !DemoMode.isActive {
                Label("iOS isn't reporting interface counters on this device.", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            usage("Wi-Fi", "wifi", snapshot.wifiIn, snapshot.wifiOut)
            usage("Cellular", "antenna.radiowaves.left.and.right", snapshot.cellularIn, snapshot.cellularOut)
            if snapshot.wiredIn + snapshot.wiredOut > 0 { usage("Wired / Hotspot", "cable.connector", snapshot.wiredIn, snapshot.wiredOut) }
            if snapshot.vpnIn + snapshot.vpnOut > 0 { usage("VPN tunnel", "lock.shield", snapshot.vpnIn, snapshot.vpnOut) }
            Text("Counters can restart from zero after 4 GB per interface (iOS keeps 32-bit totals).").font(.caption2).foregroundStyle(.secondary)
            if let s = session {
                Divider()
                Text("Live, since you opened this tool").font(.subheadline.weight(.semibold))
                StatGrid(tiles: [StatTile(label: "Down now", value: NetFormat.speed(s.rateIn * 8)), StatTile(label: "Up now", value: NetFormat.speed(s.rateOut * 8)),
                                 StatTile(label: "Session", value: NetFormat.bytes(Int64(s.wifiIn + s.wifiOut + s.cellularIn + s.cellularOut)))], columns: 3)
                if rates.count > 2 {
                    Chart {
                        ForEach(rates.indices, id: \.self) { i in
                            LineMark(x: .value("t", rates[i].0), y: .value("Mbps", rates[i].1 * 8 / 1e6)).foregroundStyle(by: .value("Dir", "Down"))
                            LineMark(x: .value("t", rates[i].0), y: .value("Mbps", rates[i].2 * 8 / 1e6)).foregroundStyle(by: .value("Dir", "Up"))
                        }
                    }
                    .chartForegroundStyleScale(["Down": Color.accentColor, "Up": Color.purple])
                    .frame(height: 140)
                }
                Button("Reset Session") { session = DataUsageSession(start: snapshot); rates = [] }
            }
            ReportExportButtons(report: { NetReport(title: "Data usage since restart", sections: [.init("Totals", [
                ("Uptime", NetFormat.duration(uptime)),
                ("Wi-Fi received", NetFormat.bytes(Int64(snapshot.wifiIn))), ("Wi-Fi sent", NetFormat.bytes(Int64(snapshot.wifiOut))),
                ("Cellular received", NetFormat.bytes(Int64(snapshot.cellularIn))), ("Cellular sent", NetFormat.bytes(Int64(snapshot.cellularOut))),
            ])]) })
        }
        .onAppear {
            if DemoMode.isActive { loadDemo(); return }
            snapshot = .current()
            session = DataUsageSession(start: snapshot)
        }
        .onReceive(timer) { _ in
            guard !DemoMode.isActive else { return }
            let s = DataUsageSnapshot.current()
            snapshot = s
            session?.update(s)
            if let x = session { rates.append((s.date, x.rateIn, x.rateOut)); if rates.count > 120 { rates.removeFirst() } }
        }
        .onDisappear { timer.upstream.connect().cancel() }
    }

    private func usage(_ title: String, _ symbol: String, _ i: UInt64, _ o: UInt64) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            VStack(alignment: .trailing) {
                Text("↓ \(NetFormat.bytes(Int64(i)))").font(.callout.monospacedDigit())
                Text("↑ \(NetFormat.bytes(Int64(o)))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func loadDemo() {
        var s = DataUsageSnapshot()
        s.wifiIn = 3_820_000_000; s.wifiOut = 412_000_000; s.cellularIn = 924_000_000; s.cellularOut = 118_000_000
        snapshot = s
        var sess = DataUsageSession(start: s); sess.rateIn = 2_400_000; sess.rateOut = 180_000; sess.wifiIn = 48_000_000; sess.wifiOut = 3_100_000
        session = sess
        let now = Date()
        var demo: [(Date, Double, Double)] = []
        for i in 0..<40 {
            let down: Double = 1_500_000 + Double((i * 37) % 11) * 150_000
            let up: Double = 120_000 + Double(i % 5) * 20_000
            demo.append((now.addingTimeInterval(Double(i)), down, up))
        }
        rates = demo
    }
}
