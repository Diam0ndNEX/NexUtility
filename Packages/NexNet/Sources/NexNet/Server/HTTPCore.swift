import Foundation
import Network

/// A parsed HTTP/1.1 request head.
public struct HTTPRequestHead: Sendable, Equatable {
    public var method: String
    public var target: String
    public var version: String
    public var headers: [String: String] // lowercased names

    public var path: String {
        let p = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        return p.removingPercentEncoding ?? p
    }
    public var query: [String: String] {
        guard let q = target.split(separator: "?", maxSplits: 1).dropFirst().first else { return [:] }
        var out: [String: String] = [:]
        for pair in q.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String($0) }
            if let k = kv.first { out[k] = kv.count > 1 ? kv[1] : "" }
        }
        return out
    }
    public func header(_ name: String) -> String? { headers[name.lowercased()] }
    public var contentLength: Int64? { header("content-length").flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) } }
    public var isChunked: Bool { header("transfer-encoding")?.lowercased().contains("chunked") ?? false }
    public var keepAlive: Bool {
        let c = header("connection")?.lowercased() ?? ""
        return version == "HTTP/1.1" ? !c.contains("close") : c.contains("keep-alive")
    }

    /// Parses the head (bytes up to and including the blank line). nil when malformed.
    public static func parse(_ data: Data) -> HTTPRequestHead? {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let request = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard request.count == 3, request[2].hasPrefix("HTTP/") else { return nil }
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let c = line.firstIndex(of: ":") else { continue }
            let name = line[..<c].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { "\($0), \(value)" } ?? value
        }
        return HTTPRequestHead(method: String(request[0]).uppercased(), target: String(request[1]), version: String(request[2]), headers: headers)
    }

    /// Index just past "\r\n\r\n", if the buffer holds a complete head.
    public static func headEnd(in buffer: Data) -> Data.Index? {
        buffer.range(of: Data("\r\n\r\n".utf8))?.upperBound
    }
}

/// Decodes "Transfer-Encoding: chunked" bodies incrementally (Finder's WebDAV uploads use it).
public struct ChunkedDecoder: Sendable {
    enum State: Sendable { case size, data(remaining: Int), dataCRLF, trailer, done }
    private var state: State = .size
    private var line = Data()
    public init() {}
    public var isDone: Bool { if case .done = state { return true }; return false }

    /// Feeds bytes, returns decoded body bytes. Leftover bytes after the end are returned in `rest`.
    public mutating func feed(_ input: Data) throws -> (body: Data, rest: Data) {
        var out = Data()
        var i = input.startIndex
        while i < input.endIndex {
            switch state {
            case .size:
                let b = input[i]; i += 1
                if b == 0x0A {
                    let s = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    line.removeAll()
                    let hex = s.split(separator: ";").first.map(String.init) ?? s
                    guard let n = Int(hex, radix: 16), n >= 0 else { throw NetError("Bad chunk size") }
                    state = n == 0 ? .trailer : .data(remaining: n)
                } else { line.append(b) }
            case .data(let remaining):
                let take = min(remaining, input.endIndex - i)
                out.append(input[i..<(i + take)])
                i += take
                state = remaining - take == 0 ? .dataCRLF : .data(remaining: remaining - take)
            case .dataCRLF:
                let b = input[i]; i += 1
                if b == 0x0A { state = .size }
            case .trailer:
                let b = input[i]; i += 1
                if b == 0x0A {
                    if line.isEmpty || line == Data([0x0D]) { state = .done; return (out, Data(input[i...])) }
                    line.removeAll()
                } else { line.append(b) }
            case .done:
                return (out, Data(input[i...]))
            }
        }
        return (out, Data())
    }
}

public enum HTTPStatus {
    public static func text(_ code: Int) -> String {
        switch code {
        case 200: "OK"; case 201: "Created"; case 204: "No Content"; case 206: "Partial Content"; case 207: "Multi-Status"
        case 301: "Moved Permanently"; case 302: "Found"; case 304: "Not Modified"
        case 400: "Bad Request"; case 401: "Unauthorized"; case 403: "Forbidden"; case 404: "Not Found"; case 405: "Method Not Allowed"
        case 409: "Conflict"; case 412: "Precondition Failed"; case 413: "Payload Too Large"; case 416: "Range Not Satisfiable"; case 423: "Locked"
        case 500: "Internal Server Error"; case 507: "Insufficient Storage"
        default: "Status"
        }
    }

    public static func head(_ code: Int, headers: [(String, String)]) -> Data {
        var s = "HTTP/1.1 \(code) \(text(code))\r\n"
        for (k, v) in headers { s += "\(k): \(v)\r\n" }
        s += "\r\n"
        return Data(s.utf8)
    }
}

public enum MimeType {
    public static func of(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "html", "htm": "text/html; charset=utf-8"
        case "json": "application/json"
        case "xml": "application/xml"
        case "js": "text/javascript"
        case "csv": "text/csv"
        case "txt", "md", "log", "swift", "py", "yml", "yaml": "text/plain; charset=utf-8"
        case "css": "text/css"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "heic": "image/heic"
        case "svg": "image/svg+xml"
        case "pdf": "application/pdf"
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "webm": "video/webm"
        case "mp3": "audio/mpeg"
        case "m4a": "audio/mp4"
        case "wav": "audio/wav"
        case "flac": "audio/flac"
        case "ogg": "audio/ogg"
        case "zip": "application/zip"
        default: "application/octet-stream"
        }
    }
}

/// Parses a single "bytes=a-b" range against a file size. nil = whole file; throws when unsatisfiable.
public func parseByteRange(_ header: String?, size: Int64) throws -> ClosedRange<Int64>? {
    guard let h = header?.trimmingCharacters(in: .whitespaces), h.lowercased().hasPrefix("bytes=") else { return nil }
    let spec = h.dropFirst(6).split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
    guard parts.count == 2, size > 0 else { throw NetError("Bad range") }
    if parts[0].isEmpty {
        guard let suffix = Int64(parts[1]), suffix > 0 else { throw NetError("Bad range") }
        return max(0, size - suffix)...(size - 1)
    }
    guard let start = Int64(parts[0]), start < size else { throw NetError("Bad range") }
    let end = parts[1].isEmpty ? size - 1 : min(size - 1, Int64(parts[1]) ?? size - 1)
    guard end >= start else { throw NetError("Bad range") }
    return start...end
}

/// Resolves a URL path inside a root folder; nil if it would escape it.
public func safeFileURL(root: URL, relative: String) -> URL? {
    let parts = relative.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
    guard !parts.contains("..") else { return nil }
    guard !parts.contains(where: { $0.contains("\0") }) else { return nil }
    var url = root
    for p in parts { url.appendPathComponent(p) }
    let r = root.standardizedFileURL.resolvingSymlinksInPath().path
    let u = url.standardizedFileURL.path
    let rootPlain = root.standardizedFileURL.path
    guard u == rootPlain || u.hasPrefix(rootPlain + "/") || u == r || u.hasPrefix(r + "/") else { return nil }
    return url
}

/// async wrappers for NWConnection.
extension NWConnection {
    func receiveData(max: Int = 262_144) async throws -> (Data?, Bool) {
        try await withCheckedThrowingContinuation { cont in
            receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, complete, error in
                if let error { cont.resume(throwing: error) } else { cont.resume(returning: (data, complete)) }
            }
        }
    }

    func sendData(_ data: Data, final: Bool = false) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            send(content: data, contentContext: final ? .finalMessage : .defaultMessage, isComplete: final, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
    }
}

/// CRC-32 (zip, IEEE 802.3).
public struct CRC32: Sendable {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public private(set) var value: UInt32 = 0
    private var crc: UInt32 = 0xFFFFFFFF
    public init() {}
    public mutating func update(_ data: Data) {
        data.withUnsafeBytes { buf in
            for b in buf { crc = Self.table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        }
        value = crc ^ 0xFFFFFFFF
    }
    public static func checksum(_ data: Data) -> UInt32 { var c = CRC32(); c.update(data); return c.value }
}
