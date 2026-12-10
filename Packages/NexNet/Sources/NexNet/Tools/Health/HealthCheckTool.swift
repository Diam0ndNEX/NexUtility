import SwiftUI
import NexCore
import NexUI

public enum HealthCheckTool {
    public static let id = "network.health"
    public static let info = ToolInfo(
        id: id, title: "Network Health Check",
        subtitle: "Guided checks: quick, full network (IPv6, DNS, MTU, captive portal, bufferbloat) or a batch of hosts",
        symbol: "stethoscope", category: .network,
        keywords: ["network check", "health check", "diagnose", "troubleshoot", "internet not working", "wifi problem", "batch", "captive portal", "mtu", "bufferbloat", "report", "isp"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { HealthCheckView() } }
}

struct HealthCheckView: View {
    @State private var o = HealthCheckOptions()
    @State private var steps: [HealthStep] = []
    @State private var task: Task<Void, Never>?
    @State private var running = false

    var body: some View {
        ToolScreen(runTitle: running ? "Checking…" : "Run Check", canRun: o.mode != .batch || !HealthCheck.targets(from: o.batchTargets).isEmpty, run: { await run() }) {
            Picker("Check", selection: $o.mode) { ForEach(HealthCheckOptions.Mode.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            Text(o.mode.detail).font(.caption).foregroundStyle(.secondary)
            if o.mode == .batch {
                TextField("Hosts or URLs, one per line", text: $o.batchTargets, axis: .vertical)
                    .lineLimit(4...12).font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            ConnectionBadge()
        } result: {
            if running {
                Button(role: .destructive) { task?.cancel() } label: { Label("Stop", systemImage: "stop.fill") }
            }
            if steps.isEmpty {
                HintText("Runs each test in order and explains anything that looks wrong. The report can be shared with your internet provider.")
            } else {
                let fails = steps.filter { $0.status == .fail }.count, warns = steps.filter { $0.status == .warn }.count
                if !running {
                    Label(fails > 0 ? "\(fails) problem\(fails == 1 ? "" : "s") found" : warns > 0 ? "Working, with \(warns) warning\(warns == 1 ? "" : "s")" : "Everything looks good",
                          systemImage: fails > 0 ? "xmark.octagon.fill" : warns > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                        .font(.headline).foregroundStyle(fails > 0 ? .red : warns > 0 ? .yellow : .green)
                }
                ForEach(steps) { s in StatusRow(status: s.status, title: s.title, value: s.value, detail: s.detail) }
                if !running { ReportExportButtons(report: { HealthCheck.report(steps, mode: o.mode) }) }
            }
        }
        .onAppear { if DemoMode.isActive && steps.isEmpty { loadDemo() } }
        .onDisappear { task?.cancel() }
    }

    private func run() async {
        running = true
        let started = Date()
        steps = HealthCheck.steps(for: o.mode, targets: HealthCheck.targets(from: o.batchTargets))
        let opts = o
        let t = Task {
            let final = await HealthCheck.run(options: opts) { step in
                Task { @MainActor in if let i = steps.firstIndex(where: { $0.id == step.id }) { steps[i] = step } }
            }
            steps = final
        }
        task = t
        await t.value
        running = false
        let fails = steps.filter { $0.status == .fail }.count, warns = steps.filter { $0.status == .warn }.count
        NetHistory.add(HealthCheckTool.id, title: "\(o.mode.title) check", summary: fails + warns == 0 ? "All good" : "\(fails) problems, \(warns) warnings", started: started, options: o)
    }

    private func loadDemo() {
        func s(_ id: String, _ t: String, _ st: HealthStatus, _ v: String, _ d: String) -> HealthStep { var x = HealthStep(id: id, title: t); x.status = st; x.value = v; x.detail = d; return x }
        steps = [s("connection", "Connection", .pass, "Wi-Fi", "IPv4 yes, IPv6 yes"),
                 s("router", "Router", .pass, "2.1 ms", "192.168.1.1 answered 5 of 5 pings."),
                 s("dns", "DNS", .pass, "14.2 ms", "Names resolve."),
                 s("internet", "Internet", .pass, "Reachable", "Web request answered in 38.0 ms."),
                 s("latency", "Latency", .pass, "10.4 ms", "Jitter 0.82 ms, loss 0 %."),
                 s("speed", "Speed", .pass, "↓ 487 Mbps  ↑ 61.8 Mbps", "Cloudflare Vienna (VIE)"),
                 s("bufferbloat", "Bufferbloat", .warn, "Grade C", "Latency rises 92 ms under load. Video calls and games may lag while something downloads.")]
    }
}
