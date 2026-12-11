import SwiftUI
import NexCore
import NexUI

public enum WebsiteTestTool {
    public static let id = "network.website"
    public static let info = ToolInfo(
        id: id, title: "Website Test",
        subtitle: "Status, redirects, timing (DNS, connect, TLS, first byte), HTTP version, certificate chain and security headers",
        symbol: "globe.badge.chevron.backward", category: .network,
        keywords: ["website", "http", "https", "status code", "redirect", "ssl", "tls", "certificate", "expiry", "headers", "security headers",
                   "ttfb", "http2", "http3", "uptime", "is it down", "curl"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { WebsiteTestView() } }
}

struct WebsiteTestView: View {
    @State private var url = "apple.com"
    @State private var compareURL = ""
    @State private var compare = false
    @State private var follow = true
    @State private var method = "GET"
    @State private var results: [WebsiteTestResult] = []
    @State private var errors: [String] = []
    @State private var showHeaders = false

    var body: some View {
        ToolScreen(runTitle: "Test", canRun: !url.trimmingCharacters(in: .whitespaces).isEmpty, run: { await run() }) {
            HostField(title: "Web address", text: $url, prompt: "example.com or https://…", onSubmit: { Task { await run() } })
            Toggle("Compare With Another Site", isOn: $compare)
            if compare { HostField(title: "Second address", text: $compareURL, prompt: "example.org") }
        } options: {
            Picker("Method", selection: $method) { Text("GET").tag("GET"); Text("HEAD").tag("HEAD") }.pickerStyle(.segmented)
            Toggle("Follow Redirects", isOn: $follow)
        } result: {
            ForEach(errors, id: \.self) { ErrorText($0) }
            if results.isEmpty && errors.isEmpty { HintText("Checks whether a site is up and how fast each step of loading it is.") }
            if results.count == 2 { comparison }
            ForEach(results.indices, id: \.self) { i in block(results[i]) }
        }
        .onAppear { if DemoMode.isActive && results.isEmpty { loadDemo() } }
    }

    private var comparison: some View {
        let a = results[0], b = results[1]
        return VStack(alignment: .leading, spacing: 4) {
            Text("Comparison").font(.subheadline.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow { Text(""); Text(URL(string: a.finalURL)?.host ?? "A").font(.caption.bold()).lineLimit(1); Text(URL(string: b.finalURL)?.host ?? "B").font(.caption.bold()).lineLimit(1) }
                GridRow { Text("Total").font(.caption); Text(NetFormat.ms(a.timing.total)).font(.caption.monospacedDigit()); Text(NetFormat.ms(b.timing.total)).font(.caption.monospacedDigit()) }
                GridRow { Text("First byte").font(.caption); Text(NetFormat.ms(a.timing.ttfb)).font(.caption.monospacedDigit()); Text(NetFormat.ms(b.timing.ttfb)).font(.caption.monospacedDigit()) }
                GridRow { Text("Protocol").font(.caption); Text(a.httpVersion ?? "–").font(.caption); Text(b.httpVersion ?? "–").font(.caption) }
                GridRow { Text("Headers grade").font(.caption); Text(a.grade).font(.caption.bold()); Text(b.grade).font(.caption.bold()) }
            }
        }
    }

    @ViewBuilder private func block(_ r: WebsiteTestResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(r.status)").font(.title2.bold().monospacedDigit()).foregroundStyle(r.status < 300 ? .green : r.status < 400 ? .yellow : .red)
                VStack(alignment: .leading) {
                    Text(HTTPURLResponse.localizedString(forStatusCode: r.status).capitalized).font(.callout)
                    Text(r.finalURL).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Text(r.grade).font(.title3.bold()).padding(8).background(gradeColor(r.grade).opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Security headers grade \(r.grade)")
            }
            TimingBar(t: r.timing)
            StatGrid(tiles: [StatTile(label: "Total", value: NetFormat.ms(r.timing.total)), StatTile(label: "First byte", value: NetFormat.ms(r.timing.ttfb)),
                             StatTile(label: "Size", value: NetFormat.bytes(r.bodyBytes)), StatTile(label: "Protocol", value: r.httpVersion ?? "–"),
                             StatTile(label: "TLS", value: r.tlsVersion ?? "None"), StatTile(label: "Server IP", value: r.remoteAddress ?? "–")])
            if r.redirects.count > 1 {
                Text("Redirects").font(.subheadline.weight(.semibold))
                ForEach(r.redirects) { h in
                    HStack(alignment: .top) {
                        Text("\(h.status)").font(.caption.monospacedDigit().bold()).foregroundStyle(h.status < 300 ? .green : .yellow)
                        Text(h.url).font(.caption.monospaced()).lineLimit(2).textSelection(.enabled)
                    }
                }
            }
            if let t = r.trustError { ErrorText("Certificate problem: \(t)") }
            if !r.certificates.isEmpty {
                Text("Certificate chain").font(.subheadline.weight(.semibold))
                ForEach(r.certificates) { c in CertRow(cert: c) }
            }
            Text("Security headers").font(.subheadline.weight(.semibold))
            ForEach(r.securityHeaders) { h in
                StatusRow(status: h.present ? .pass : .warn, title: h.name, detail: h.present ? (h.value ?? "") : h.advice)
            }
            DisclosureGroup("All Response Headers (\(r.headers.count))", isExpanded: $showHeaders) {
                ForEach(r.headers.indices, id: \.self) { i in
                    VStack(alignment: .leading) {
                        Text(r.headers[i].0).font(.caption.bold())
                        Text(r.headers[i].1).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            ReportExportButtons(report: { report(r) })
        }
        .padding(.vertical, 4)
    }

    private func gradeColor(_ g: String) -> Color { g.hasPrefix("A") ? .green : g == "B" ? .mint : g == "C" ? .yellow : .red }

    private func report(_ r: WebsiteTestResult) -> NetReport {
        NetReport(title: "Website test: \(URL(string: r.url)?.host ?? r.url)", sections: [
            .init("Response", [("URL", r.url), ("Final URL", r.finalURL), ("Status", "\(r.status)"), ("Protocol", r.httpVersion ?? "–"), ("TLS", [r.tlsVersion, r.cipher].compactMap { $0 }.joined(separator: " ")), ("Server", r.remoteAddress ?? "–"), ("Size", NetFormat.bytes(r.bodyBytes))]),
            .init("Timing", [("DNS", NetFormat.ms(r.timing.dns)), ("Connect", NetFormat.ms(r.timing.connect)), ("TLS", NetFormat.ms(r.timing.tls)), ("First byte", NetFormat.ms(r.timing.ttfb)), ("Download", NetFormat.ms(r.timing.download)), ("Total", NetFormat.ms(r.timing.total))]),
            .init("Redirects", r.redirects.map { ("\($0.status)", $0.url) }),
            .init("Certificates", r.certificates.map { ($0.subject, "Issuer: \($0.issuer)\nValid until: \($0.notAfter.map { NetFormat.timestamp.string(from: $0) } ?? "?")\nKey: \($0.publicKey), \($0.signatureAlgorithm)") }),
            .init("Security headers (grade \(r.grade))", r.securityHeaders.map { ($0.name, $0.present ? ($0.value ?? "present") : "missing") }),
            .init("Headers", r.headers),
        ])
    }

    private func run() async {
        errors = []; results = []
        let start = Date()
        var targets = [url]
        if compare, !compareURL.trimmingCharacters(in: .whitespaces).isEmpty { targets.append(compareURL) }
        targets.forEach { NetStores.shared.noteHost($0) }
        let m = method, f = follow
        let out = await withTaskGroup(of: (Int, Result<WebsiteTestResult, Error>).self) { g in
            for (i, t) in targets.enumerated() {
                g.addTask { do { return (i, .success(try await WebsiteTester.run(t, method: m, followRedirects: f))) } catch { return (i, .failure(error)) } }
            }
            var all: [(Int, Result<WebsiteTestResult, Error>)] = []
            for await r in g { all.append(r) }
            return all.sorted { $0.0 < $1.0 }
        }
        for (i, r) in out {
            switch r {
            case .success(let res): results.append(res)
            case .failure(let e): errors.append("\(targets[i]): \(e.localizedDescription)")
            }
        }
        if let r = results.first { NetHistory.add(WebsiteTestTool.id, title: URL(string: r.finalURL)?.host ?? url, summary: "HTTP \(r.status) in \(NetFormat.ms(r.timing.total)), grade \(r.grade)", started: start) }
    }

    private func loadDemo() {
        let checks = WebsiteTester.securityHeaderChecks(headers: [("Strict-Transport-Security", "max-age=31536000; includeSubDomains"), ("X-Content-Type-Options", "nosniff"), ("X-Frame-Options", "SAMEORIGIN"), ("Referrer-Policy", "strict-origin")], https: true)
        let cert = CertificateInfo(subject: "CN=www.apple.com, O=Apple Inc., C=US", issuer: "CN=Apple Public EV Server RSA CA 1 - G1, O=Apple Inc., C=US",
                                   notBefore: Date().addingTimeInterval(-90 * 86400), notAfter: Date().addingTimeInterval(214 * 86400), serial: "4F:2A",
                                   sha256: "AB:CD", altNames: ["www.apple.com", "apple.com"], publicKey: "RSA 2048 bit", signatureAlgorithm: "SHA-256 with RSA")
        results = [WebsiteTestResult(url: "https://apple.com", finalURL: "https://www.apple.com/", status: 200,
                                     redirects: [.init(id: 0, url: "https://apple.com/", status: 301), .init(id: 1, url: "https://www.apple.com/", status: 200)],
                                     timing: .init(dns: 8.2, connect: 11.5, tls: 19.8, ttfb: 42.6, download: 61.0, total: 158.3),
                                     httpVersion: "HTTP/2", tlsVersion: "TLS 1.3", cipher: "AES-128-GCM", remoteAddress: "17.253.144.10:443",
                                     headers: [("Content-Type", "text/html; charset=utf-8"), ("Server", "Apple")], bodyBytes: 214_300, certificates: [cert],
                                     trustError: nil, securityHeaders: checks, grade: WebsiteTester.grade(checks, https: true))]
    }
}

struct TimingBar: View {
    let t: WebsiteTestResult.Timing
    var body: some View {
        let parts: [(String, Double, Color)] = [("DNS", t.dns ?? 0, .teal), ("Connect", t.connect ?? 0, .blue), ("TLS", t.tls ?? 0, .purple),
                                                ("Wait", t.ttfb ?? 0, .orange), ("Download", t.download ?? 0, .green)]
        let sum = max(1, parts.map(\.1).reduce(0, +))
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(parts.indices, id: \.self) { i in
                        Rectangle().fill(parts[i].2).frame(width: max(0, geo.size.width * parts[i].1 / sum))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            HStack(spacing: 10) {
                ForEach(parts.indices, id: \.self) { i in
                    HStack(spacing: 3) { Circle().fill(parts[i].2).frame(width: 7, height: 7); Text("\(parts[i].0) \(NetFormat.ms(parts[i].1))").font(.caption2.monospacedDigit()) }
                }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .combine)
    }
}

struct CertRow: View {
    let cert: CertificateInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(cert.subject.components(separatedBy: ", ").first { $0.hasPrefix("CN=") }?.dropFirst(3).description ?? cert.subject).font(.callout.weight(.medium))
            Text("Issued by " + (cert.issuer.components(separatedBy: ", ").first { $0.hasPrefix("CN=") }?.dropFirst(3).description ?? cert.issuer)).font(.caption).foregroundStyle(.secondary)
            if let d = cert.daysLeft, let end = cert.notAfter {
                Text(d < 0 ? "Expired \(-d) days ago" : "Valid until \(end.formatted(date: .abbreviated, time: .omitted)) · \(d) days left")
                    .font(.caption).foregroundStyle(d < 0 ? .red : d < 21 ? .orange : .green)
            }
            Text("\(cert.publicKey) · \(cert.signatureAlgorithm)").font(.caption2).foregroundStyle(.secondary)
            if !cert.altNames.isEmpty { Text(cert.altNames.prefix(8).joined(separator: ", ") + (cert.altNames.count > 8 ? " +\(cert.altNames.count - 8)" : "")).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(3) }
        }
    }
}
