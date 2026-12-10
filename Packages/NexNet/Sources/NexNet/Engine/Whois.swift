import Foundation
import Network

public struct WhoisResult: Sendable {
    public enum Kind: String, Sendable { case domain = "Domain", ip = "IP address", asn = "AS number" }
    public var query: String
    public var kind: Kind
    public var source: String
    public var fields: [(label: String, value: String)]
    public var registrar: String?
    public var created: Date?
    public var updated: Date?
    public var expires: Date?
    public var nameServers: [String]
    public var status: [String]
    public var abuse: String?
    public var raw: String

    public var daysUntilExpiry: Int? {
        expires.map { Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: $0).day ?? 0 }
    }
}

public enum WhoisQueryKind {
    /// Decides whether the input is a domain, IP or ASN.
    public static func classify(_ input: String) -> (WhoisResult.Kind, String) {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = s.uppercased()
        if upper.hasPrefix("AS"), let n = Int(upper.dropFirst(2)) { return (.asn, String(n)) }
        if let n = Int(s), n > 0, n < 4_300_000_000, !s.contains(".") { return (.asn, String(n)) }
        let host = HostResolver.cleanHost(s)
        if let ip = IPAddress(host) { return (.ip, ip.description) }
        // Whois wants the registrable domain; keep as typed (minus www.) and let RDAP redirect.
        var d = host.lowercased()
        if d.hasPrefix("www.") { d = String(d.dropFirst(4)) }
        return (.domain, d)
    }
}

public enum WhoisClient {
    /// HTTP fetcher (swappable in tests).
    nonisolated(unsafe) public static var fetch: @Sendable (URL) async throws -> (Data, Int) = { url in
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("application/rdap+json, application/json", forHTTPHeaderField: "Accept")
        let (d, r) = try await URLSession.shared.data(for: req)
        return (d, (r as? HTTPURLResponse)?.statusCode ?? 0)
    }
    /// Port-43 whois (swappable in tests).
    nonisolated(unsafe) public static var port43: @Sendable (_ server: String, _ query: String) async throws -> String = { s, q in try await rawWhois(server: s, query: q) }

    public static func lookup(_ input: String) async throws -> WhoisResult {
        let (kind, q) = WhoisQueryKind.classify(input)
        guard !q.isEmpty else { throw NetError("Enter a domain, IP address or AS number.") }
        let path: String = switch kind {
        case .domain: "domain/\(q)"
        case .ip: "ip/\(q)"
        case .asn: "autnum/\(q)"
        }
        // RDAP first (rdap.org redirects to the right registry), classic whois as fallback.
        do {
            let (data, code) = try await fetch(URL(string: "https://rdap.org/\(path)")!)
            if code == 200, let r = parseRDAP(data, query: q, kind: kind) { return r }
            if code == 404 && kind == .domain {
                // Some TLDs have no RDAP: try whois before saying it's free.
            }
        } catch { /* fall through to port 43 */ }
        let text = try await whoisWithReferral(kind == .asn ? "AS\(q)" : q)
        return parseWhoisText(text.text, query: q, kind: kind, source: text.server)
    }

    /// Asks whois.iana.org, follows "refer:" (and registrar referrals for .com/.net) up to 3 hops.
    static func whoisWithReferral(_ query: String) async throws -> (text: String, server: String) {
        var server = "whois.iana.org"
        var text = try await port43(server, query)
        for _ in 0..<3 {
            guard let next = referral(in: text), next.lowercased() != server.lowercased() else { break }
            server = next
            let q = server.hasPrefix("whois.verisign-grs") ? "=\(query)" : (server == "whois.denic.de" ? "-T dn \(query)" : query)
            guard let t = try? await port43(server, q), !t.isEmpty else { break }
            text = t
        }
        return (text, server)
    }

    /// "refer: whois.nic.at" / "Registrar WHOIS Server: whois.markmonitor.com" / "whois: whois.arin.net".
    public static func referral(in text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let l = line.trimmingCharacters(in: .whitespaces)
            let lower = l.lowercased()
            for key in ["refer:", "whois:", "registrar whois server:", "referralserver:"] where lower.hasPrefix(key) {
                var v = l.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
                if let r = v.range(of: "whois://") { v = String(v[r.upperBound...]) }
                if v.contains("://") { continue }
                if let c = v.firstIndex(of: ":") { v = String(v[..<c]) }
                if !v.isEmpty && v.contains(".") { return v }
            }
        }
        return nil
    }

    static func rawWhois(server: String, query: String) async throws -> String {
        let conn = NWConnection(host: NWEndpoint.Host(server), port: 43, using: .tcp)
        let queue = DispatchQueue(label: "nexnet.whois")
        defer { conn.cancel() }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            let once = OnceFlag()
            var buffer = Data()
            func finish(_ r: Result<String, Error>) { if once.set() { cont.resume(with: r) } }
            func read() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, done, err in
                    if let data { buffer.append(data) }
                    if done || err != nil || buffer.count > 512_000 {
                        if buffer.isEmpty, let err { finish(.failure(err)) }
                        else { finish(.success(String(decoding: buffer, as: UTF8.self))) }
                    } else { read() }
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: Data((query + "\r\n").utf8), completion: .contentProcessed { _ in })
                    read()
                case .failed(let e): finish(.failure(e))
                default: break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 12) {
                if buffer.isEmpty { finish(.failure(NetError("\(server) didn't answer."))) }
                else { finish(.success(String(decoding: buffer, as: UTF8.self))) }
            }
        }
    }

    // MARK: Parsing

    static let rdapDate: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    static let rdapDateFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func date(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let d = rdapDate.date(from: t) ?? rdapDateFrac.date(from: t) { return d }
        let formats = ["yyyy-MM-dd'T'HH:mm:ss'Z'", "yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd", "dd-MMM-yyyy", "dd.MM.yyyy", "yyyy.MM.dd", "yyyyMMdd", "dd/MM/yyyy"]
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        for fmt in formats {
            f.dateFormat = fmt
            if let d = f.date(from: String(t.prefix(fmt.replacingOccurrences(of: "'", with: "").count + 6))) ?? f.date(from: t) { return d }
        }
        return nil
    }

    public static func parseRDAP(_ data: Data, query: String, kind: WhoisResult.Kind) -> WhoisResult? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var r = WhoisResult(query: query, kind: kind, source: "RDAP", fields: [], nameServers: [], status: [], raw: prettyJSON(data))
        if let port43 = obj["port43"] as? String { r.source = "RDAP (\(port43))" }
        for e in obj["events"] as? [[String: Any]] ?? [] {
            guard let action = e["eventAction"] as? String, let d = (e["eventDate"] as? String).flatMap(date) else { continue }
            switch action {
            case "registration": r.created = d
            case "last changed": r.updated = d
            case "expiration": r.expires = d
            default: break
            }
        }
        r.status = obj["status"] as? [String] ?? []
        r.nameServers = (obj["nameservers"] as? [[String: Any]] ?? []).compactMap { ($0["ldhName"] as? String)?.lowercased() }
        func vcardName(_ entity: [String: Any]) -> String? {
            guard let v = entity["vcardArray"] as? [Any], v.count > 1, let props = v[1] as? [[Any]] else { return nil }
            for p in props where (p.first as? String) == "fn" { if let s = p.last as? String, !s.isEmpty { return s } }
            return nil
        }
        func vcardEmail(_ entity: [String: Any]) -> String? {
            guard let v = entity["vcardArray"] as? [Any], v.count > 1, let props = v[1] as? [[Any]] else { return nil }
            for p in props where (p.first as? String) == "email" { if let s = p.last as? String, !s.isEmpty { return s } }
            return nil
        }
        func walk(_ entities: [[String: Any]]) {
            for e in entities {
                let roles = e["roles"] as? [String] ?? []
                if roles.contains("registrar"), r.registrar == nil { r.registrar = vcardName(e) }
                if roles.contains("abuse"), r.abuse == nil { r.abuse = vcardEmail(e) }
                if roles.contains("registrant"), let n = vcardName(e) { r.fields.append(("Registrant", n)) }
                walk(e["entities"] as? [[String: Any]] ?? [])
            }
        }
        walk(obj["entities"] as? [[String: Any]] ?? [])
        switch kind {
        case .domain:
            if let n = obj["ldhName"] as? String { r.fields.insert(("Domain", n.lowercased()), at: 0) }
            if let sec = obj["secureDNS"] as? [String: Any], let signed = sec["delegationSigned"] as? Bool {
                r.fields.append(("DNSSEC", signed ? "Signed" : "Unsigned"))
            }
        case .ip:
            if let s = obj["startAddress"] as? String, let e = obj["endAddress"] as? String { r.fields.append(("Range", "\(s) – \(e)")) }
            if let cidrs = obj["cidr0_cidrs"] as? [[String: Any]] {
                let list = cidrs.compactMap { c -> String? in
                    guard let p = (c["v4prefix"] ?? c["v6prefix"]) as? String, let l = c["length"] as? Int else { return nil }
                    return "\(p)/\(l)"
                }
                if !list.isEmpty { r.fields.append(("CIDR", list.joined(separator: ", "))) }
            }
            if let n = obj["name"] as? String { r.fields.append(("Network name", n)) }
            if let c = obj["country"] as? String { r.fields.append(("Country", c)) }
            if let t = obj["type"] as? String { r.fields.append(("Type", t)) }
            if r.registrar == nil, let ents = obj["entities"] as? [[String: Any]], let first = ents.first(where: { ($0["roles"] as? [String] ?? []).contains("registrant") }) {
                r.registrar = vcardName(first)
            }
        case .asn:
            if let n = obj["name"] as? String { r.fields.append(("Name", n)) }
            if let s = obj["startAutnum"] as? Int { r.fields.insert(("AS number", "AS\(s)"), at: 0) }
            if let c = obj["country"] as? String { r.fields.append(("Country", c)) }
        }
        if r.registrar == nil, kind != .domain, let ents = obj["entities"] as? [[String: Any]] {
            r.registrar = ents.compactMap(vcardName).first
        }
        return r
    }

    /// Pulls common fields out of classic whois text (formats differ by registry, so many key spellings).
    public static func parseWhoisText(_ text: String, query: String, kind: WhoisResult.Kind, source: String) -> WhoisResult {
        var r = WhoisResult(query: query, kind: kind, source: "whois (\(source))", fields: [], nameServers: [], status: [], raw: text)
        var currentKeyIsNS = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("%") || line.hasPrefix("#") || line.hasPrefix(">>>") { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let colon = trimmed.firstIndex(of: ":") else {
                // Indented name server lists (.uk, .eu style).
                if currentKeyIsNS, !trimmed.isEmpty, trimmed.contains("."), !trimmed.contains(" ") { r.nameServers.append(trimmed.lowercased()) }
                else if trimmed.isEmpty { currentKeyIsNS = false }
                continue
            }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            currentKeyIsNS = ["name servers", "nameservers", "nserver"].contains(key) && value.isEmpty
            guard !value.isEmpty else { continue }
            switch key {
            case "registrar", "sponsoring registrar", "registrar name", "registrar-name":
                if r.registrar == nil { r.registrar = value }
            case "creation date", "created", "registered", "registered on", "domain registration date", "created on", "registration time", "regdate":
                if r.created == nil { r.created = date(value) }
            case "registry expiry date", "registrar registration expiration date", "expiry date", "expires", "expiration date", "paid-till", "expires on", "expire date", "renewal date", "expiration time":
                if r.expires == nil { r.expires = date(value) }
            case "updated date", "changed", "last updated", "last-update", "last modified", "updated", "lastupdated":
                if r.updated == nil { r.updated = date(value.components(separatedBy: " ").first ?? value) ?? date(value) }
            case "name server", "nserver", "nameserver", "name servers", "nameservers":
                let ns = value.split(separator: " ").first.map { String($0).lowercased() } ?? value.lowercased()
                if !r.nameServers.contains(ns) { r.nameServers.append(ns) }
            case "domain status", "status", "state":
                let st = value.split(separator: " ").first.map(String.init) ?? value
                if !r.status.contains(st) { r.status.append(st) }
            case "registrar abuse contact email", "abuse-mailbox", "orgabuseemail", "abuse contact":
                if r.abuse == nil { r.abuse = value }
            case "netrange", "inetnum", "inet6num", "cidr", "netname", "orgname", "org-name", "country", "descr", "origin", "originas", "as-name", "asname", "aut-num", "organization", "registrant", "registrant organization", "dnssec":
                if !r.fields.contains(where: { $0.label.lowercased() == key }) { r.fields.append((key.prefix(1).uppercased() + key.dropFirst(), value)) }
            default: break
            }
        }
        return r
    }

    static func prettyJSON(_ data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return String(decoding: data, as: UTF8.self)
        }
        return String(decoding: d, as: UTF8.self)
    }
}
