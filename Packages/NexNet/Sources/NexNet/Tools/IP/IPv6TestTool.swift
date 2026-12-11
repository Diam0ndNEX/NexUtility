import SwiftUI
import NexCore
import NexUI

public enum IPv6TestTool {
    public static let id = "network.ipv6"
    public static let info = ToolInfo(
        id: id, title: "IPv6 Test",
        subtitle: "Checks your IPv6 address, DNS, IPv6-only sites and whether IPv6 is preferred (score out of 10)",
        symbol: "6.circle", category: .network,
        keywords: ["ipv6", "ipv6 test", "dual stack", "aaaa", "test-ipv6", "ipv6 ready"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { IPv6TestView() } }
}

struct IPv6TestView: View {
    @State private var report: IPv6Report?
    @State private var running = false

    var body: some View {
        ToolScreen(runTitle: "Test IPv6", run: { await run() }) {
            ConnectionBadge()
            Text("Wi-Fi and cellular can differ: run it on both.").font(.caption).foregroundStyle(.secondary)
        } result: {
            if let r = report {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(r.score)").font(.system(size: 52, weight: .bold, design: .rounded)).foregroundStyle(r.score >= 9 ? .green : r.score >= 5 ? .yellow : .secondary)
                    Text("/ 10").font(.title3).foregroundStyle(.secondary)
                }
                Text(r.summary).font(.callout)
                ForEach(r.checks) { c in StatusRow(status: c.passed == nil ? .info : c.passed! ? .pass : .fail, title: c.title, detail: c.detail) }
                ReportExportButtons(report: { NetReport(title: "IPv6 test", sections: [.init("Score \(r.score)/10", r.checks.map { ($0.title, "\($0.passed == true ? "Pass" : "Fail"): \($0.detail)") })]) })
            } else {
                HintText(running ? "Testing…" : "IPv6 is the newer internet address system. Most things work without it, but it can be faster and avoids shared addresses (CGNAT).")
            }
        }
        .onAppear { if DemoMode.isActive && report == nil {
            report = IPv6Report(checks: [.init(title: "IPv6 address", passed: true, detail: "2001:db8:4f2a:1c00::5 (Wi-Fi)"),
                                         .init(title: "IPv6 DNS records", passed: true, detail: "Your DNS returns AAAA (IPv6) records."),
                                         .init(title: "IPv6-only site", passed: true, detail: "Reached Cloudflare over IPv6."),
                                         .init(title: "Dual-stack site uses IPv6", passed: true, detail: "Sites with both get IPv6 (preferred)."),
                                         .init(title: "IPv6 DNS server", passed: true, detail: "A DNS server on IPv6 answered in 11.8 ms.")])
        } }
    }

    private func run() async {
        running = true; defer { running = false }
        let start = Date()
        let r = await IPv6Test.run()
        report = r
        NetHistory.add(IPv6TestTool.id, title: "IPv6 test", summary: "\(r.score)/10 · \(r.summary)", started: start)
    }
}
