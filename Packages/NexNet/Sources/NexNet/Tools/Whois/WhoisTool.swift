import SwiftUI
import NexCore
import NexUI

public enum WhoisTool {
    public static let id = "network.whois"
    public static let info = ToolInfo(
        id: id, title: "Whois",
        subtitle: "Owner, registrar, dates and name servers of a domain, IP address or AS number (RDAP and whois)",
        symbol: "person.text.rectangle", category: .network,
        keywords: ["whois", "rdap", "domain", "registrar", "expiry", "expiration", "owner", "asn", "ip owner", "abuse contact", "name servers"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { WhoisView() } }
}

struct WhoisView: View {
    @State private var query = "apple.com"
    @State private var result: WhoisResult?
    @State private var error: String?
    @State private var showRaw = false

    var body: some View {
        ToolScreen(runTitle: "Look Up", canRun: !query.trimmingCharacters(in: .whitespaces).isEmpty, run: { await run() }) {
            HostField(title: "Domain, IP or AS", text: $query, prompt: "example.com, 1.1.1.1 or AS13335", onSubmit: { Task { await run() } })
        } result: {
            if let error { ErrorText(error) }
            if let r = result {
                HStack {
                    Text(r.query).font(.headline)
                    Text(r.kind.rawValue).font(.caption).padding(.horizontal, 6).padding(.vertical, 2).background(.fill.tertiary, in: Capsule())
                    Spacer()
                }
                if let days = r.daysUntilExpiry, let exp = r.expires {
                    let tint: Color = days < 0 ? .red : days < 30 ? .orange : .green
                    Label(days < 0 ? "Expired \(-days) days ago" : "Expires in \(days) days · \(exp.formatted(date: .abbreviated, time: .omitted))",
                          systemImage: days < 30 ? "exclamationmark.triangle.fill" : "calendar.badge.clock")
                        .foregroundStyle(tint).font(.callout.weight(.medium))
                }
                if let reg = r.registrar { ValueRow(r.kind == .domain ? "Registrar" : "Organisation", reg) }
                ForEach(r.fields.indices, id: \.self) { i in ValueRow(r.fields[i].label, r.fields[i].value) }
                if let c = r.created { ValueRow("Created", c.formatted(date: .long, time: .omitted)) }
                if let u = r.updated { ValueRow("Updated", u.formatted(date: .long, time: .omitted)) }
                if !r.nameServers.isEmpty { ValueRow("Name servers", r.nameServers.joined(separator: "\n")) }
                if !r.status.isEmpty { ValueRow("Status", r.status.joined(separator: "\n")) }
                if let a = r.abuse { ValueRow("Abuse contact", a) }
                Text("Source: \(r.source)").font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Raw Response", isExpanded: $showRaw) {
                    ScrollView(.horizontal) { Text(r.raw.prefix(60_000)).font(.caption2.monospaced()).textSelection(.enabled) }
                }
                ReportExportButtons(report: { report(r) })
            } else if error == nil {
                HintText("Domains use RDAP (structured data) first and fall back to classic whois. Many registries hide owner details for privacy.")
            }
        }
        .onAppear { if DemoMode.isActive && result == nil { loadDemo() } }
    }

    private func report(_ r: WhoisResult) -> NetReport {
        var rows: [(String, String)] = [("Query", r.query), ("Type", r.kind.rawValue), ("Source", r.source)]
        if let reg = r.registrar { rows.append(("Registrar", reg)) }
        rows += r.fields.map { ($0.label, $0.value) }
        if let c = r.created { rows.append(("Created", NetFormat.timestamp.string(from: c))) }
        if let e = r.expires { rows.append(("Expires", NetFormat.timestamp.string(from: e))) }
        if !r.nameServers.isEmpty { rows.append(("Name servers", r.nameServers.joined(separator: "\n"))) }
        if !r.status.isEmpty { rows.append(("Status", r.status.joined(separator: "\n"))) }
        return NetReport(title: "Whois: \(r.query)", sections: [.init("Summary", rows), .init("Raw", [("", String(r.raw.prefix(20_000)))])])
    }

    private func run() async {
        error = nil
        let start = Date()
        NetStores.shared.noteHost(query)
        do {
            let r = try await WhoisClient.lookup(query)
            result = r
            NetHistory.add(WhoisTool.id, title: r.query, summary: [r.registrar, r.expires.map { "expires \($0.formatted(date: .abbreviated, time: .omitted))" }].compactMap { $0 }.joined(separator: ", "), started: start)
        } catch {
            result = nil
            self.error = error.localizedDescription
        }
    }

    private func loadDemo() {
        var r = WhoisResult(query: "apple.com", kind: .domain, source: "RDAP (whois.markmonitor.com)", fields: [("Domain", "apple.com"), ("DNSSEC", "Unsigned")],
                            nameServers: ["a.ns.apple.com", "b.ns.apple.com", "c.ns.apple.com", "d.ns.apple.com"],
                            status: ["client delete prohibited", "client transfer prohibited", "server update prohibited"], raw: "{ … }")
        r.registrar = "MarkMonitor Inc."
        r.created = Calendar.current.date(from: DateComponents(year: 1987, month: 2, day: 19))
        r.expires = Calendar.current.date(byAdding: .day, value: 432, to: Date())
        r.abuse = "abusecomplaints@markmonitor.com"
        result = r
    }
}
