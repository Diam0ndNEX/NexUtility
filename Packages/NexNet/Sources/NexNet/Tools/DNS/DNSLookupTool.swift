import SwiftUI
import NexCore
import NexUI

public enum DNSLookupTool {
    public static let id = "network.dns"
    public static let info = ToolInfo(
        id: id, title: "DNS Lookup",
        subtitle: "Any record type from any resolver (UDP, TCP, DoH), compare resolvers, propagation, SPF/DKIM/DMARC",
        symbol: "server.rack", category: .network,
        keywords: ["dns", "nslookup", "dig", "a record", "aaaa", "mx", "txt", "cname", "ns", "soa", "srv", "caa", "ptr", "reverse dns",
                   "doh", "dns over https", "dnssec", "propagation", "spf", "dkim", "dmarc", "email", "resolver"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { DNSLookupView() } }
}

struct DNSLookupOptions: Codable, Equatable {
    enum Mode: String, CaseIterable, Codable, Identifiable {
        case lookup, compare, propagation, email
        var id: String { rawValue }
        var title: String { switch self { case .lookup: "Lookup"; case .compare: "Compare"; case .propagation: "Propagation"; case .email: "Email" } }
    }
    enum ResolverChoice: String, CaseIterable, Codable, Identifiable {
        case system, cloudflare, google, quad9, adguard, opendns, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: "System (current DNS)"
            case .custom: "Custom…"
            default: PublicResolver.common.first { $0.name.lowercased() == rawValue }?.name ?? rawValue.capitalized
            }
        }
    }
    var name = "apple.com"
    var mode: Mode = .lookup
    var type: DNSRecordType = .A
    var allTypes = false
    var resolver: ResolverChoice = .system
    var useDoH = false
    var custom = ""
    var dnssec = true
    var dkimSelector = ""

    var server: DNSServer {
        switch resolver {
        case .system: return .system
        case .custom:
            let c = custom.trimmingCharacters(in: .whitespaces)
            return c.lowercased().hasPrefix("https://") ? .doh(c) : .udp(c)
        default:
            guard let r = PublicResolver.common.first(where: { $0.name.lowercased() == resolver.rawValue }) else { return .system }
            return useDoH ? .doh(r.doh ?? "") : .udp(r.ip)
        }
    }
}

struct DNSLookupView: View {
    @State private var o = DNSLookupOptions()
    @State private var answers: [(DNSRecordType, DNSAnswer)] = []
    @State private var compare: [DNSAnswer] = []
    @State private var propagation: [PropagationRow] = []
    @State private var email: EmailDNSReport?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: o.mode == .email ? "Check Domain" : "Look Up", canRun: !o.name.trimmingCharacters(in: .whitespaces).isEmpty, run: { await run() }) {
            HostField(title: o.mode == .email ? "Domain" : "Name or IP", text: $o.name, prompt: "example.com or 8.8.8.8", onSubmit: { Task { await run() } })
            Picker("Mode", selection: $o.mode) { ForEach(DNSLookupOptions.Mode.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            if o.mode != .email {
                Picker("Record Type", selection: $o.type) { ForEach(DNSRecordType.lookupTypes) { Text($0.name).tag($0) } }
                    .disabled(o.allTypes && o.mode == .lookup)
                if o.mode == .lookup { Toggle("All Common Types", isOn: $o.allTypes) }
            }
            Text(modeHint).font(.caption).foregroundStyle(.secondary)
        } options: {
            if o.mode == .lookup || o.mode == .email {
                Picker("Resolver", selection: $o.resolver) { ForEach(DNSLookupOptions.ResolverChoice.allCases) { Text($0.title).tag($0) } }
                if o.resolver == .custom {
                    TextField("IP or https:// DoH address", text: $o.custom).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                } else if o.resolver != .system {
                    Toggle("DNS over HTTPS", isOn: $o.useDoH)
                }
                Toggle("Ask for DNSSEC", isOn: $o.dnssec)
            }
            if o.mode == .email {
                TextField("Extra DKIM selector", text: $o.dkimSelector).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
        } result: {
            result
        }
        .onAppear { if DemoMode.isActive && answers.isEmpty { Task { await loadDemo() } } }
    }

    private var modeHint: String {
        switch o.mode {
        case .lookup: "An IP address is looked up in reverse (PTR) automatically."
        case .compare: "Asks your DNS and five public resolvers at once, over UDP and DNS-over-HTTPS."
        case .propagation: "Asks \(PublicResolver.all.count) resolvers around the world whether they see the same answer."
        case .email: "Checks mail servers, SPF, DMARC and DKIM for a domain."
        }
    }

    @ViewBuilder private var result: some View {
        if let error { ErrorText(error) }
        switch o.mode {
        case .lookup:
            if answers.isEmpty && error == nil { HintText("Pick a record type and look it up.") }
            ForEach(answers.indices, id: \.self) { i in AnswerBlock(type: answers[i].0, answer: answers[i].1, showType: answers.count > 1) }
            if !answers.isEmpty { ReportExportButtons(report: { lookupReport }) }
        case .compare:
            if compare.isEmpty && error == nil { HintText("Shows where resolvers disagree, and how fast each one is.") }
            ForEach(compare.indices, id: \.self) { i in AnswerBlock(type: o.type, answer: compare[i], showType: false, title: compare[i].server.label + (compare[i].transport.isEmpty ? "" : " · \(compare[i].transport)")) }
            if !compare.isEmpty { ReportExportButtons(report: { NetReport(title: "DNS comparison: \(o.name) \(o.type.name)", sections: compare.map { a in .init(a.server.label, [("Time", NetFormat.ms(a.ms)), ("Status", a.statusText), ("Answers", a.answers.map(\.value).joined(separator: "\n"))]) }) }) }
        case .propagation:
            if propagation.isEmpty && error == nil { HintText("Useful after changing a record: see which resolvers already have the new value.") }
            if !propagation.isEmpty {
                let c = DNSPropagation.consensus(propagation)
                Label("\(c.count) of \(propagation.count) resolvers agree", systemImage: c.count == propagation.count ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(c.count == propagation.count ? .green : .orange)
                ForEach(propagation) { row in
                    HStack(alignment: .top) {
                        Image(systemName: row.values == c.values && !row.values.isEmpty ? "checkmark.circle.fill" : row.answer.ok ? "exclamationmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(row.values == c.values && !row.values.isEmpty ? .green : row.answer.ok ? .orange : .red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(row.resolver.name) · \(row.resolver.location)").font(.callout.weight(.medium))
                            Text(row.values.isEmpty ? row.answer.statusText : row.values.joined(separator: "\n")).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Spacer()
                        Text(NetFormat.ms(row.answer.ms)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                ReportExportButtons(report: { NetReport(title: "DNS propagation: \(o.name) \(o.type.name)", sections: [.init("Resolvers", propagation.map { ("\($0.resolver.name) (\($0.resolver.ip))", $0.values.isEmpty ? $0.answer.statusText : $0.values.joined(separator: "\n")) })]) })
            }
        case .email:
            if let e = email {
                ForEach(e.findings) { f in
                    StatusRow(status: f.level == .good ? .pass : f.level == .warning ? .warn : f.level == .bad ? .fail : .info, title: f.title, detail: f.detail)
                }
                if let spf = e.spf { ValueRow("SPF", spf) }
                if let d = e.dmarc { ValueRow("DMARC", d) }
                ForEach(e.dkim.indices, id: \.self) { i in ValueRow("DKIM \(e.dkim[i].selector)", e.dkim[i].record) }
                ReportExportButtons(report: { NetReport(title: "Email DNS check: \(e.domain)", sections: [.init("Findings", e.findings.map { ($0.title, $0.detail) }), .init("Records", [("MX", e.mx.joined(separator: "\n")), ("SPF", e.spf ?? "none"), ("DMARC", e.dmarc ?? "none")] + e.dkim.map { ("DKIM \($0.selector)", $0.record) })]) })
            } else if error == nil {
                HintText("Type a domain you send email from, like yourcompany.com.")
            }
        }
    }

    private var lookupReport: NetReport {
        NetReport(title: "DNS lookup: \(o.name)", sections: answers.map { t, a in
            .init("\(t.name) via \(a.server.label)", [("Status", a.statusText), ("Time", NetFormat.ms(a.ms)), ("Transport", a.transport)] +
                  a.answers.map { ($0.typeName + " TTL \($0.ttl)", $0.value) })
        })
    }

    private func run() async {
        error = nil
        let start = Date()
        NetStores.shared.noteHost(o.name)
        if o.resolver == .custom, o.custom.trimmingCharacters(in: .whitespaces).isEmpty, o.mode == .lookup { error = "Enter the custom resolver's IP or DoH address."; return }
        switch o.mode {
        case .lookup:
            let isIP = IPAddress(HostResolver.cleanHost(o.name)) != nil
            let types: [DNSRecordType] = isIP ? [.PTR] : (o.allTypes ? [.A, .AAAA, .CNAME, .MX, .TXT, .NS, .SOA, .CAA, .HTTPS] : [o.type])
            let server = o.server
            let name = o.name, dnssec = o.dnssec
            let results = await withTaskGroup(of: (Int, DNSRecordType, DNSAnswer).self) { g in
                for (i, t) in types.enumerated() { g.addTask { (i, t, await DNSClient.query(name, type: t, server: server, dnssec: dnssec)) } }
                var out: [(Int, DNSRecordType, DNSAnswer)] = []
                for await r in g { out.append(r) }
                return out.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
            }
            answers = results
            NetHistory.add(DNSLookupTool.id, title: "\(o.name) \(types.count == 1 ? types[0].name : "all types")",
                           summary: results.map { "\($0.0.name): \($0.1.statusText)" }.joined(separator: ", "), started: start, options: o)
        case .compare:
            var servers: [DNSServer] = [.system]
            for r in PublicResolver.common { servers.append(.udp(r.ip)); if let d = r.doh { servers.append(.doh(d)) } }
            let name = o.name, type = o.type
            compare = await withTaskGroup(of: (Int, DNSAnswer).self) { g in
                for (i, s) in servers.enumerated() { g.addTask { (i, await DNSClient.query(name, type: type, server: s)) } }
                var out: [(Int, DNSAnswer)] = []
                for await r in g { out.append(r) }
                return out.sorted { $0.0 < $1.0 }.map(\.1)
            }
        case .propagation:
            propagation = await DNSPropagation.run(name: DNSClient.normalize(o.name), type: IPAddress(HostResolver.cleanHost(o.name)) != nil ? .PTR : o.type)
        case .email:
            email = await EmailDNS.check(domain: o.name, server: o.server, extraSelectors: [o.dkimSelector])
            if let e = email { NetHistory.add(DNSLookupTool.id, title: "Email check \(e.domain)", summary: e.findings.map(\.title).joined(separator: "; "), started: start) }
        }
    }

    private func loadDemo() async {
        o.name = "apple.com"; o.allTypes = true
        func rec(_ t: DNSRecordType, _ v: String, ttl: UInt32 = 3600) -> DNSRecord { DNSRecord(name: "apple.com.", typeCode: t.rawValue, ttl: ttl, value: v, rdata: []) }
        func ans(_ recs: [DNSRecord], ms: Double) -> DNSAnswer { DNSAnswer(server: .udp("1.1.1.1"), message: nil, records: recs, ms: ms, transport: "UDP", error: nil) }
        answers = [
            (.A, ans([rec(.A, "17.253.144.10", ttl: 1800)], ms: 11.2)),
            (.AAAA, ans([rec(.AAAA, "2620:149:af0::10", ttl: 1800)], ms: 12.9)),
            (.MX, ans([rec(.MX, "10 mx-in.g.apple.com."), rec(.MX, "20 mx-in-hfd.apple.com.")], ms: 14.0)),
            (.TXT, ans([rec(.TXT, "\"v=spf1 include:_spf.apple.com include:_spf-txn.apple.com ~all\"")], ms: 15.3)),
            (.NS, ans([rec(.NS, "a.ns.apple.com."), rec(.NS, "b.ns.apple.com.")], ms: 9.8)),
        ]
    }
}

struct AnswerBlock: View {
    let type: DNSRecordType
    let answer: DNSAnswer
    var showType = true
    var title: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title ?? (showType ? type.name : answer.server.label)).font(.subheadline.weight(.semibold))
                if answer.message?.authenticatedData == true {
                    Label("DNSSEC", systemImage: "checkmark.shield.fill").font(.caption2.weight(.semibold)).foregroundStyle(.green).labelStyle(.titleAndIcon)
                }
                Spacer()
                Text(NetFormat.ms(answer.ms)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if answer.answers.isEmpty || answer.error != nil || (answer.message?.rcode ?? 0) != 0 {
                Text(answer.statusText).font(.caption).foregroundStyle(answer.error != nil || (answer.message?.rcode ?? 0) != 0 ? .red : .secondary)
            }
            ForEach(answer.answers.filter { $0.typeCode != DNSRecordType.RRSIG.rawValue }) { r in
                HStack(alignment: .firstTextBaseline) {
                    if r.typeCode != type.rawValue { Text(r.typeName).font(.caption2.weight(.bold)).foregroundStyle(.secondary) }
                    Text(r.value).font(.callout.monospaced()).textSelection(.enabled)
                    Spacer(minLength: 4)
                    Text("TTL \(r.ttl)").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                }
                .contextMenu { Button { Clipboard.copy(r.value) } label: { Label("Copy", systemImage: "doc.on.doc") } }
            }
        }
        .padding(.vertical, 2)
    }
}
