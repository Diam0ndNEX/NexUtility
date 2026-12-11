import Foundation
import Security
import CryptoKit

/// Minimal X.509 reader: subject, issuer, validity, SANs, key, signature algorithm (DER).
public struct CertificateInfo: Sendable, Equatable, Identifiable {
    public var id: String { sha256 }
    public var subject: String
    public var issuer: String
    public var notBefore: Date?
    public var notAfter: Date?
    public var serial: String
    public var sha256: String
    public var altNames: [String]
    public var publicKey: String
    public var signatureAlgorithm: String

    public var daysLeft: Int? {
        notAfter.map { Int(($0.timeIntervalSinceNow / 86400).rounded(.down)) }
    }
}

public enum X509 {
    struct Node { let tag: UInt8; let start: Int; let length: Int; let header: Int; var end: Int { start + header + length } ; var content: Int { start + header } }

    static func node(_ d: [UInt8], at i: Int) -> Node? {
        guard i + 2 <= d.count else { return nil }
        let tag = d[i]
        var len = Int(d[i + 1])
        var header = 2
        if len & 0x80 != 0 {
            let n = len & 0x7F
            guard n > 0, n <= 4, i + 2 + n <= d.count else { return nil }
            len = 0
            for k in 0..<n { len = len << 8 | Int(d[i + 2 + k]) }
            header += n
        }
        guard i + header + len <= d.count else { return nil }
        return Node(tag: tag, start: i, length: len, header: header)
    }

    static func children(_ d: [UInt8], of n: Node) -> [Node] {
        var out: [Node] = []
        var i = n.content
        while i < n.end, let c = node(d, at: i) { out.append(c); i = c.end }
        return out
    }

    static let oidNames: [String: String] = [
        "2.5.4.3": "CN", "2.5.4.6": "C", "2.5.4.7": "L", "2.5.4.8": "ST", "2.5.4.10": "O", "2.5.4.11": "OU",
        "1.2.840.113549.1.1.11": "SHA-256 with RSA", "1.2.840.113549.1.1.12": "SHA-384 with RSA", "1.2.840.113549.1.1.13": "SHA-512 with RSA",
        "1.2.840.113549.1.1.5": "SHA-1 with RSA", "1.2.840.10045.4.3.2": "ECDSA with SHA-256", "1.2.840.10045.4.3.3": "ECDSA with SHA-384",
        "1.2.840.10045.4.3.4": "ECDSA with SHA-512", "1.3.101.112": "Ed25519", "1.2.840.113549.1.1.10": "RSA-PSS",
        "1.2.840.113549.1.1.1": "RSA", "1.2.840.10045.2.1": "EC", "1.2.840.10045.3.1.7": "P-256", "1.3.132.0.34": "P-384", "1.3.132.0.35": "P-521",
    ]

    static func oid(_ d: [UInt8], _ n: Node) -> String {
        let b = Array(d[n.content..<n.end])
        guard let first = b.first else { return "" }
        var parts = [Int(first) / 40, Int(first) % 40]
        var v = 0
        for x in b.dropFirst() {
            v = v << 7 | Int(x & 0x7F)
            if x & 0x80 == 0 { parts.append(v); v = 0 }
        }
        return parts.map(String.init).joined(separator: ".")
    }

    static func string(_ d: [UInt8], _ n: Node) -> String {
        let b = Array(d[n.content..<n.end])
        if n.tag == 0x1E { // BMPString
            var s = ""
            var i = 0
            while i + 1 < b.count { if let u = UnicodeScalar(UInt16(b[i]) << 8 | UInt16(b[i + 1])) { s.unicodeScalars.append(u) }; i += 2 }
            return s
        }
        return String(decoding: b, as: UTF8.self)
    }

    static func name(_ d: [UInt8], _ n: Node) -> String {
        var parts: [String] = []
        for set in children(d, of: n) {
            for atv in children(d, of: set) {
                let kv = children(d, of: atv)
                guard kv.count == 2 else { continue }
                let key = oid(d, kv[0])
                parts.append("\(oidNames[key] ?? key)=\(string(d, kv[1]))")
            }
        }
        return parts.joined(separator: ", ")
    }

    static func time(_ d: [UInt8], _ n: Node) -> Date? {
        let s = String(decoding: d[n.content..<n.end], as: UTF8.self)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = n.tag == 0x17 ? "yyMMddHHmmss'Z'" : "yyyyMMddHHmmss'Z'"
        return f.date(from: s)
    }

    public static func parse(_ der: [UInt8]) -> CertificateInfo? {
        guard let cert = node(der, at: 0), cert.tag == 0x30 else { return nil }
        let top = children(der, of: cert)
        guard top.count >= 3 else { return nil }
        var tbs = children(der, of: top[0])
        if tbs.first?.tag == 0xA0 { tbs.removeFirst() } // version
        guard tbs.count >= 6 else { return nil }
        let serial = der[tbs[0].content..<tbs[0].end].map { String(format: "%02X", $0) }.joined(separator: ":")
        let issuer = name(der, tbs[2])
        let validity = children(der, of: tbs[3])
        let subject = name(der, tbs[4])
        // Key type and size.
        var keyText = "Unknown"
        let spki = children(der, of: tbs[5])
        if spki.count == 2 {
            let alg = children(der, of: spki[0])
            let algOID = alg.first.map { oid(der, $0) } ?? ""
            if algOID == "1.2.840.113549.1.1.1" {
                // BIT STRING → SEQUENCE { modulus INTEGER, exponent }
                if let seq = node(der, at: spki[1].content + 1), let mod = children(der, of: seq).first {
                    var bits = mod.length * 8
                    if der[mod.content] == 0 { bits -= 8 }
                    keyText = "RSA \(bits) bit"
                }
            } else if algOID == "1.2.840.10045.2.1" {
                let curve = alg.count > 1 ? oid(der, alg[1]) : ""
                keyText = "EC \(oidNames[curve] ?? curve)"
            } else {
                keyText = oidNames[algOID] ?? algOID
            }
        }
        // Subject alternative names (extension 2.5.29.17).
        var sans: [String] = []
        if let ext = tbs.first(where: { $0.tag == 0xA3 }), let extSeq = children(der, of: ext).first {
            for e in children(der, of: extSeq) {
                let parts = children(der, of: e)
                guard let o = parts.first, oid(der, o) == "2.5.29.17", let octet = parts.last, let gn = node(der, at: octet.content) else { continue }
                for item in children(der, of: gn) {
                    if item.tag == 0x82 { sans.append(String(decoding: der[item.content..<item.end], as: UTF8.self)) }
                    if item.tag == 0x87, let ip = IPAddress(bytes: Array(der[item.content..<item.end])) { sans.append(ip.description) }
                }
            }
        }
        let sigAlg = children(der, of: top[1]).first.map { oid(der, $0) } ?? ""
        return CertificateInfo(subject: subject, issuer: issuer,
                               notBefore: validity.count > 0 ? time(der, validity[0]) : nil,
                               notAfter: validity.count > 1 ? time(der, validity[1]) : nil,
                               serial: serial, sha256: SHA256Hex.hash(der), altNames: sans, publicKey: keyText,
                               signatureAlgorithm: oidNames[sigAlg] ?? sigAlg)
    }
}

enum SHA256Hex {
    static func hash(_ b: [UInt8]) -> String { SHA256.hash(data: Data(b)).map { String(format: "%02X", $0) }.joined(separator: ":") }
}

public struct WebsiteTestResult: Sendable {
    public struct Hop: Sendable, Identifiable { public var id: Int; public let url: String; public let status: Int }
    public struct Timing: Sendable { public var dns: Double?; public var connect: Double?; public var tls: Double?; public var ttfb: Double?; public var download: Double?; public var total: Double }
    public struct HeaderCheck: Sendable, Identifiable { public var id: String { name }; public let name: String; public let present: Bool; public let value: String?; public let advice: String }

    public var url: String
    public var finalURL: String
    public var status: Int
    public var redirects: [Hop]
    public var timing: Timing
    public var httpVersion: String?
    public var tlsVersion: String?
    public var cipher: String?
    public var remoteAddress: String?
    public var headers: [(String, String)]
    public var bodyBytes: Int64
    public var certificates: [CertificateInfo]
    public var trustError: String?
    public var securityHeaders: [HeaderCheck]
    public var grade: String
}

/// Loads a URL and records redirects, timing (DNS, connect, TLS, first byte), protocol, certificate chain and headers.
public enum WebsiteTester {
    public static func normalize(_ input: String) -> URL? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), let h = u.host, !h.isEmpty else { return nil }
        return u
    }

    public static func run(_ input: String, method: String = "GET", followRedirects: Bool = true, timeout: TimeInterval = 20) async throws -> WebsiteTestResult {
        guard let url = normalize(input) else { throw NetError("Enter a web address, like example.com.") }
        let delegate = WebsiteDelegate(follow: followRedirects)
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = timeout
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(NetHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let started = Date()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            if let trust = delegate.trustError { throw NetError("Certificate problem: \(trust)") }
            throw NetError(NetHTTP.describe(error))
        }
        let total = Date().timeIntervalSince(started) * 1000
        guard let http = response as? HTTPURLResponse else { throw NetError("Not an HTTP response.") }
        let m = delegate.metrics
        let last = m?.transactionMetrics.last
        func ms(_ a: Date?, _ b: Date?) -> Double? { guard let a, let b else { return nil }; return b.timeIntervalSince(a) * 1000 }
        let firstWithConnect = m?.transactionMetrics.first { $0.connectStartDate != nil }
        let timing = WebsiteTestResult.Timing(
            dns: ms(firstWithConnect?.domainLookupStartDate, firstWithConnect?.domainLookupEndDate),
            connect: ms(firstWithConnect?.connectStartDate, firstWithConnect?.secureConnectionStartDate ?? firstWithConnect?.connectEndDate),
            tls: ms(firstWithConnect?.secureConnectionStartDate, firstWithConnect?.secureConnectionEndDate),
            ttfb: ms(last?.requestStartDate, last?.responseStartDate),
            download: ms(last?.responseStartDate, last?.responseEndDate),
            total: total)
        let headers = http.allHeaderFields.compactMap { k, v -> (String, String)? in
            guard let k = k as? String else { return nil }
            return (k, "\(v)")
        }.sorted { $0.0.lowercased() < $1.0.lowercased() }
        let checks = securityHeaderChecks(headers: headers, https: http.url?.scheme == "https")
        var hops = delegate.redirects
        hops.append(.init(id: hops.count, url: http.url?.absoluteString ?? url.absoluteString, status: http.statusCode))
        return WebsiteTestResult(
            url: url.absoluteString, finalURL: http.url?.absoluteString ?? url.absoluteString, status: http.statusCode,
            redirects: hops, timing: timing, httpVersion: last?.networkProtocolName.map(protocolName),
            tlsVersion: last?.negotiatedTLSProtocolVersion.map(tlsName), cipher: last?.negotiatedTLSCipherSuite.map(cipherName),
            remoteAddress: last?.remoteAddress.map { a in last?.remotePort.map { "\(a):\($0)" } ?? a },
            headers: headers, bodyBytes: Int64(data.count), certificates: delegate.certificates, trustError: delegate.trustError,
            securityHeaders: checks, grade: grade(checks, https: http.url?.scheme == "https"))
    }

    static func protocolName(_ p: String) -> String {
        switch p { case "h2": "HTTP/2"; case "h3": "HTTP/3 (QUIC)"; case "http/1.1": "HTTP/1.1"; case "http/1.0": "HTTP/1.0"; default: p }
    }
    static func tlsName(_ v: tls_protocol_version_t) -> String {
        switch v.rawValue {
        case 0x0304: "TLS 1.3"
        case 0x0303: "TLS 1.2"
        case 0x0302: "TLS 1.1"
        case 0x0301: "TLS 1.0"
        default: String(format: "TLS 0x%04X", v.rawValue)
        }
    }
    static func cipherName(_ c: tls_ciphersuite_t) -> String {
        switch c.rawValue {
        case 0x1301: "AES-128-GCM"
        case 0x1302: "AES-256-GCM"
        case 0x1303: "ChaCha20-Poly1305"
        case 0xC02B, 0xC02F: "ECDHE AES-128-GCM"
        case 0xC02C, 0xC030: "ECDHE AES-256-GCM"
        case 0xCCA8, 0xCCA9: "ECDHE ChaCha20-Poly1305"
        default: String(format: "0x%04X", c.rawValue)
        }
    }

    public static func securityHeaderChecks(headers: [(String, String)], https: Bool) -> [WebsiteTestResult.HeaderCheck] {
        func value(_ n: String) -> String? { headers.first { $0.0.caseInsensitiveCompare(n) == .orderedSame }?.1 }
        let csp = value("Content-Security-Policy")
        return [
            .init(name: "Strict-Transport-Security", present: value("Strict-Transport-Security") != nil, value: value("Strict-Transport-Security"),
                  advice: "Tells browsers to always use HTTPS."),
            .init(name: "Content-Security-Policy", present: csp != nil, value: csp, advice: "Limits where scripts and content may load from."),
            .init(name: "X-Content-Type-Options", present: value("X-Content-Type-Options")?.lowercased() == "nosniff", value: value("X-Content-Type-Options"),
                  advice: "Should be nosniff."),
            .init(name: "X-Frame-Options", present: value("X-Frame-Options") != nil || (csp?.contains("frame-ancestors") ?? false),
                  value: value("X-Frame-Options") ?? (csp?.contains("frame-ancestors") == true ? "via CSP frame-ancestors" : nil), advice: "Stops other sites from framing this one (clickjacking)."),
            .init(name: "Referrer-Policy", present: value("Referrer-Policy") != nil, value: value("Referrer-Policy"), advice: "Controls what's sent in the Referer header."),
            .init(name: "Permissions-Policy", present: value("Permissions-Policy") != nil, value: value("Permissions-Policy"), advice: "Restricts camera, microphone and other features."),
        ]
    }

    /// A+ … F like securityheaders.com, simplified: points per header, HTTPS required for anything above D.
    public static func grade(_ checks: [WebsiteTestResult.HeaderCheck], https: Bool) -> String {
        let points = checks.reduce(0) { $0 + ($1.present ? ($1.name == "Content-Security-Policy" || $1.name == "Strict-Transport-Security" ? 25 : 12) : 0) }
        if !https { return points >= 40 ? "D" : "F" }
        switch points {
        case 98...: return "A+"
        case 74...: return "A"
        case 50...: return "B"
        case 37...: return "C"
        case 24...: return "D"
        case 12...: return "E"
        default: return "F"
        }
    }
}

final class WebsiteDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let follow: Bool
    private let lock = NSLock()
    private(set) var redirects: [WebsiteTestResult.Hop] = []
    private(set) var certificates: [CertificateInfo] = []
    private(set) var trustError: String?
    private var _metrics: URLSessionTaskMetrics?
    var metrics: URLSessionTaskMetrics? { lock.lock(); defer { lock.unlock() }; return _metrics }

    init(follow: Bool) { self.follow = follow }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        lock.lock()
        redirects.append(.init(id: redirects.count, url: response.url?.absoluteString ?? "", status: response.statusCode))
        let tooMany = redirects.count > 15
        lock.unlock()
        completionHandler(follow && !tooMany ? request : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil); return
        }
        var error: CFError?
        let ok = SecTrustEvaluateWithError(trust, &error)
        let chain = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
        let infos = chain.compactMap { X509.parse(Array(SecCertificateCopyData($0) as Data)) }
        lock.lock()
        if certificates.isEmpty || challenge.protectionSpace.host == task.currentRequest?.url?.host { certificates = infos }
        if !ok { trustError = (error.map { CFErrorCopyDescription($0) as String }) ?? "The certificate isn't trusted." }
        lock.unlock()
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.lock(); _metrics = metrics; lock.unlock()
    }
}
