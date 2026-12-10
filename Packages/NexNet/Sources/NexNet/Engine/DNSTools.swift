import Foundation

/// Network owner of an IP via Team Cymru's DNS service (origin.asn.cymru.com).
public struct ASNInfo: Sendable, Equatable, Codable {
    public var asn: Int
    public var prefix: String
    public var country: String
    public var registry: String
    public var name: String?
    public var summary: String { "AS\(asn)" + (name.map { " \($0)" } ?? "") }
}

public enum ASNLookup {
    /// "13335 | 1.1.1.0/24 | US | apnic | 2011-08-11" → ASNInfo (name filled later).
    public static func parseOrigin(_ txt: String) -> ASNInfo? {
        let f = txt.replacingOccurrences(of: "\"", with: "").split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard f.count >= 4, let asn = Int(f[0].split(separator: " ").first ?? "") else { return nil }
        return ASNInfo(asn: asn, prefix: f[1], country: f[2], registry: f[3], name: nil)
    }

    /// "13335 | US | apnic | 2010-07-14 | CLOUDFLARENET, US" → "CLOUDFLARENET, US".
    public static func parseName(_ txt: String) -> String? {
        let f = txt.replacingOccurrences(of: "\"", with: "").split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard f.count >= 5, !f[4].isEmpty else { return nil }
        return f[4]
    }

    public static func originName(for ip: IPAddress) -> String {
        if ip.family == .v4 { return ip.bytes.reversed().map(String.init).joined(separator: ".") + ".origin.asn.cymru.com" }
        let nibbles = ip.bytes.flatMap { [String($0 >> 4, radix: 16), String($0 & 0xF, radix: 16)] }
        return nibbles.reversed().joined(separator: ".") + ".origin6.asn.cymru.com"
    }

    public static func lookup(_ ip: IPAddress) async -> ASNInfo? {
        let server = DNSServer.udp("1.1.1.1")
        let a = await DNSClient.query(originName(for: ip), type: .TXT, server: server, timeout: 2.5, dnssec: false)
        guard let txt = a.answers.first(where: { $0.typeCode == DNSRecordType.TXT.rawValue })?.value, var info = parseOrigin(txt) else { return nil }
        let n = await DNSClient.query("AS\(info.asn).asn.cymru.com", type: .TXT, server: server, timeout: 2.5, dnssec: false)
        info.name = n.answers.first(where: { $0.typeCode == DNSRecordType.TXT.rawValue }).flatMap { parseName($0.value) }
        return info
    }

    public static func lookup(asn: Int) async -> String? {
        let n = await DNSClient.query("AS\(asn).asn.cymru.com", type: .TXT, server: .udp("1.1.1.1"), timeout: 2.5, dnssec: false)
        return n.answers.first.flatMap { parseName($0.value) }
    }
}

/// SPF, DMARC, DKIM and MX checks for a mail domain.
public struct EmailDNSReport: Sendable {
    public enum Level: Sendable { case good, warning, bad, info }
    public struct Finding: Sendable, Identifiable {
        public var id: String { title + detail }
        public let level: Level
        public let title: String
        public let detail: String
    }
    public var domain: String
    public var mx: [String]
    public var spf: String?
    public var dmarc: String?
    public var dkim: [(selector: String, record: String)]
    public var findings: [Finding]
}

public enum EmailDNS {
    public static let commonSelectors = ["default", "google", "selector1", "selector2", "k1", "k2", "s1", "s2", "dkim", "mail", "smtp", "mxvault", "fm1", "fm2", "fm3", "protonmail", "protonmail2", "protonmail3", "zoho", "mandrill", "everlytickey1", "key1", "sig1"]

    /// Joins TXT character-strings: "\"v=spf1 \" \"-all\"" → "v=spf1 -all".
    public static func txtJoined(_ value: String) -> String {
        var out = ""
        var inQuote = false
        var escaped = false
        for c in value {
            if escaped { out.append(c); escaped = false; continue }
            if c == "\\" && inQuote { escaped = true; continue }
            if c == "\"" { inQuote.toggle(); continue }
            if inQuote { out.append(c) }
        }
        return out.isEmpty ? value : out
    }

    /// Reviews an SPF record.
    public static func reviewSPF(_ records: [String]) -> [EmailDNSReport.Finding] {
        let spf = records.filter { $0.lowercased().hasPrefix("v=spf1") }
        if spf.isEmpty { return [.init(level: .bad, title: "No SPF record", detail: "Anyone can send mail that claims to come from this domain. Add a TXT record starting with v=spf1.")] }
        if spf.count > 1 { return [.init(level: .bad, title: "Several SPF records", detail: "Only one v=spf1 record is allowed; receivers treat this as an error (permerror).")] }
        let r = spf[0]
        let terms = r.split(separator: " ").map { $0.lowercased() }
        var out: [EmailDNSReport.Finding] = []
        let lookups = terms.filter { t in
            var m = Substring(t)
            if let f = m.first, "+-~?".contains(f) { m = m.dropFirst() }
            let name = m.split(whereSeparator: { ":/=".contains($0) }).first.map(String.init) ?? ""
            return ["include", "a", "mx", "ptr", "exists", "redirect"].contains(name)
        }.count
        if terms.contains("+all") || terms.contains("all") {
            out.append(.init(level: .bad, title: "SPF allows everyone (+all)", detail: "Any server may send as this domain. Use -all or ~all."))
        } else if terms.contains("-all") {
            out.append(.init(level: .good, title: "SPF is strict (-all)", detail: r))
        } else if terms.contains("~all") {
            out.append(.init(level: .good, title: "SPF soft-fails others (~all)", detail: r))
        } else if terms.contains("?all") {
            out.append(.init(level: .warning, title: "SPF is neutral (?all)", detail: "Unlisted servers are neither allowed nor refused."))
        } else if !terms.contains(where: { $0.hasPrefix("redirect=") }) {
            out.append(.init(level: .warning, title: "SPF has no 'all' rule", detail: r))
        } else {
            out.append(.init(level: .good, title: "SPF found (redirect)", detail: r))
        }
        if lookups > 10 { out.append(.init(level: .bad, title: "SPF needs \(lookups) DNS lookups", detail: "More than 10 makes SPF fail (permerror).")) }
        if terms.contains("ptr") { out.append(.init(level: .warning, title: "SPF uses ptr", detail: "The ptr mechanism is deprecated and slow.")) }
        return out
    }

    public static func reviewDMARC(_ record: String?) -> [EmailDNSReport.Finding] {
        guard let r = record, r.lowercased().hasPrefix("v=dmarc1") else {
            return [.init(level: .bad, title: "No DMARC record", detail: "Add a TXT record at _dmarc.<domain>, for example v=DMARC1; p=quarantine; rua=mailto:…")]
        }
        let tags = Dictionary(r.split(separator: ";").compactMap { part -> (String, String)? in
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            return kv.count == 2 ? (kv[0], kv[1]) : nil
        }, uniquingKeysWith: { a, _ in a })
        var out: [EmailDNSReport.Finding] = []
        switch tags["p"] {
        case "reject": out.append(.init(level: .good, title: "DMARC policy: reject", detail: r))
        case "quarantine": out.append(.init(level: .good, title: "DMARC policy: quarantine", detail: r))
        case "none": out.append(.init(level: .warning, title: "DMARC policy: none (monitor only)", detail: "Spoofed mail is still delivered. Move to quarantine or reject once reports look clean."))
        default: out.append(.init(level: .bad, title: "DMARC has no valid policy", detail: r))
        }
        if let pct = tags["pct"], let n = Int(pct), n < 100 {
            out.append(.init(level: .warning, title: "DMARC applies to \(n)% of mail", detail: "pct=\(n)"))
        }
        if tags["rua"] == nil { out.append(.init(level: .info, title: "No DMARC reports requested", detail: "Add rua=mailto:… to receive aggregate reports.")) }
        return out
    }

    public static func check(domain input: String, server: DNSServer = .system, extraSelectors: [String] = []) async -> EmailDNSReport {
        let domain = HostResolver.cleanHost(input).lowercased()
        async let mxA = DNSClient.query(domain, type: .MX, server: server)
        async let txtA = DNSClient.query(domain, type: .TXT, server: server)
        async let dmarcA = DNSClient.query("_dmarc." + domain, type: .TXT, server: server)
        let mx = await mxA.answers.filter { $0.typeCode == DNSRecordType.MX.rawValue }.map(\.value)
            .sorted { (Int($0.split(separator: " ").first ?? "") ?? 0) < (Int($1.split(separator: " ").first ?? "") ?? 0) }
        let txt = await txtA.answers.filter { $0.typeCode == DNSRecordType.TXT.rawValue }.map { txtJoined($0.value) }
        let dmarc = await dmarcA.answers.filter { $0.typeCode == DNSRecordType.TXT.rawValue }.map { txtJoined($0.value) }.first { $0.lowercased().hasPrefix("v=dmarc1") }
        var selectors: [String] = []
        for s in extraSelectors.map({ $0.trimmingCharacters(in: .whitespaces) }) + commonSelectors where !s.isEmpty && !selectors.contains(s) { selectors.append(s) }
        let dkim: [(String, String)] = await withTaskGroup(of: (String, String)?.self) { group in
            for sel in selectors {
                group.addTask {
                    let a = await DNSClient.query("\(sel)._domainkey.\(domain)", type: .TXT, server: server, timeout: 2.5, dnssec: false)
                    guard let rec = a.answers.first(where: { $0.typeCode == DNSRecordType.TXT.rawValue }) else { return nil }
                    let t = txtJoined(rec.value)
                    return t.contains("p=") || t.lowercased().contains("v=dkim1") ? (sel, t) : nil
                }
            }
            var found: [(String, String)] = []
            for await r in group { if let r { found.append(r) } }
            return found.sorted { $0.0 < $1.0 }
        }
        var findings: [EmailDNSReport.Finding] = []
        if mx.isEmpty {
            findings.append(.init(level: .warning, title: "No MX records", detail: "This domain doesn't receive email (or uses the A record as fallback)."))
        } else if mx.count == 1, mx[0].hasSuffix(" .") {
            findings.append(.init(level: .info, title: "Null MX", detail: "The domain says it never receives email (RFC 7505)."))
        } else {
            findings.append(.init(level: .good, title: "\(mx.count) mail server\(mx.count == 1 ? "" : "s")", detail: mx.joined(separator: "\n")))
        }
        findings += reviewSPF(txt)
        findings += reviewDMARC(dmarc)
        if dkim.isEmpty {
            findings.append(.init(level: .warning, title: "No DKIM key found", detail: "Checked \(selectors.count) common selectors. Your provider may use another one: type it under Options."))
        } else {
            findings.append(.init(level: .good, title: "DKIM key\(dkim.count == 1 ? "" : "s") found", detail: dkim.map { $0.0 }.joined(separator: ", ")))
        }
        return EmailDNSReport(domain: domain, mx: mx, spf: txt.first { $0.lowercased().hasPrefix("v=spf1") }, dmarc: dmarc,
                              dkim: dkim.map { (selector: $0.0, record: $0.1) }, findings: findings)
    }
}

/// DNS benchmark: cached and uncached lookups against several resolvers.
public struct DNSBenchmarkResult: Sendable, Identifiable, Equatable {
    public var id: String { server.id }
    public let server: DNSServer
    public var name: String
    /// Lookups of names the resolver likely has cached (second query of the same name).
    public var cached: [Double?]
    /// First lookups of popular names (often uncached at the resolver too).
    public var uncached: [Double?]
    /// Lookups of random names that can't be cached anywhere.
    public var random: [Double?]

    public var cachedStats: LatencyStats { LatencyStats(samples: cached) }
    public var uncachedStats: LatencyStats { LatencyStats(samples: uncached) }
    public var randomStats: LatencyStats { LatencyStats(samples: random) }
    public var reliability: Double {
        let all = cached + uncached + random
        return all.isEmpty ? 0 : Double(all.compactMap { $0 }.count) / Double(all.count)
    }
    /// Lower is better: weighted median with a penalty for failures.
    public var score: Double {
        let c = cachedStats.median ?? 2000, u = uncachedStats.median ?? 2000, r = randomStats.median ?? 2000
        return c * 0.5 + u * 0.3 + r * 0.2 + (1 - reliability) * 1000
    }
}

public enum DNSBenchmark {
    public static let popularDomains = [
        "google.com", "youtube.com", "facebook.com", "instagram.com", "wikipedia.org", "apple.com", "amazon.com", "netflix.com",
        "microsoft.com", "x.com", "reddit.com", "whatsapp.com", "tiktok.com", "linkedin.com", "yahoo.com", "bing.com",
        "live.com", "office.com", "zoom.us", "twitch.tv", "github.com", "openai.com", "spotify.com", "pinterest.com",
        "ebay.com", "paypal.com", "cloudflare.com", "adobe.com", "dropbox.com", "icloud.com", "discord.com", "telegram.org",
        "booking.com", "imdb.com", "nytimes.com", "bbc.co.uk", "cnn.com", "weather.com", "duckduckgo.com", "stackoverflow.com",
        "quora.com", "salesforce.com", "shopify.com", "samsung.com", "aliexpress.com", "temu.com", "canva.com", "roblox.com",
        "steampowered.com", "orf.at",
    ]

    public static func run(servers: [DNSServer], domains: Int = 20, onProgress: @escaping @Sendable (Double, DNSBenchmarkResult) -> Void) async -> [DNSBenchmarkResult] {
        let names = Array(popularDomains.shuffled().prefix(max(5, min(domains, popularDomains.count))))
        var results: [DNSBenchmarkResult] = servers.map { DNSBenchmarkResult(server: $0, name: $0.label, cached: [], uncached: [], random: []) }
        let total = Double(servers.count * names.count)
        var done = 0.0
        // Servers run in parallel; the names one after another per server so results aren't skewed by bursts.
        await withTaskGroup(of: (Int, DNSBenchmarkResult).self) { group in
            for (i, server) in servers.enumerated() {
                group.addTask {
                    var r = DNSBenchmarkResult(server: server, name: server.label, cached: [], uncached: [], random: [])
                    for name in names {
                        if Task.isCancelled { break }
                        let first = await DNSClient.query(name, type: .A, server: server, timeout: 2, dnssec: false)
                        r.uncached.append(first.ok && first.message?.rcode ?? 0 == 0 ? first.ms : nil)
                        let second = await DNSClient.query(name, type: .A, server: server, timeout: 2, dnssec: false)
                        r.cached.append(second.ok ? second.ms : nil)
                    }
                    for _ in 0..<max(3, names.count / 4) {
                        if Task.isCancelled { break }
                        let random = "nex-\(UUID().uuidString.prefix(8).lowercased()).example.com"
                        let a = await DNSClient.query(random, type: .A, server: server, timeout: 2, dnssec: false)
                        // NXDOMAIN is a valid, complete answer here.
                        r.random.append(a.message != nil || (a.error == nil) ? a.ms : nil)
                    }
                    return (i, r)
                }
            }
            for await (i, r) in group {
                results[i] = r
                done += Double(names.count)
                onProgress(done / max(1, total), r)
            }
        }
        return results.sorted { $0.score < $1.score }
    }
}

/// Checks the same record on many public resolvers (DNS propagation).
public struct PropagationRow: Sendable, Identifiable {
    public var id: String { resolver.id }
    public let resolver: PublicResolver
    public let answer: DNSAnswer
    public var values: [String] { answer.answers.filter { $0.typeCode != DNSRecordType.CNAME.rawValue && $0.typeCode != DNSRecordType.RRSIG.rawValue }.map(\.value).sorted() }
}

public enum DNSPropagation {
    public static func run(name: String, type: DNSRecordType) async -> [PropagationRow] {
        await withTaskGroup(of: PropagationRow.self) { group in
            for r in PublicResolver.all {
                group.addTask { PropagationRow(resolver: r, answer: await DNSClient.query(name, type: type, server: .udp(r.ip), timeout: 3, dnssec: false)) }
            }
            var rows: [PropagationRow] = []
            for await row in group { rows.append(row) }
            return rows.sorted { $0.resolver.name < $1.resolver.name }
        }
    }

    /// The answer most resolvers agree on, and how many agree.
    public static func consensus(_ rows: [PropagationRow]) -> (values: [String], count: Int) {
        var counts: [[String]: Int] = [:]
        for r in rows where r.answer.ok && !r.values.isEmpty { counts[r.values, default: 0] += 1 }
        guard let best = counts.max(by: { $0.value < $1.value }) else { return ([], 0) }
        return (best.key, best.value)
    }
}
