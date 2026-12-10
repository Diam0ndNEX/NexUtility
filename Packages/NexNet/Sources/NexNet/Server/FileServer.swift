import Foundation
import Network
import NexCore

public struct FileServerOptions: Codable, Sendable, Equatable {
    public var port: UInt16 = 8080
    public var readOnly = false
    public var pin = ""
    public var webDAV = true
    public var idleMinutes = 15
    public var keepAwake = true
    public init() {}
}

public struct TransferLogEntry: Sendable, Identifiable, Equatable {
    public let id = UUID()
    public let date = Date()
    public let client: String
    public let action: String
    public let name: String
    public let bytes: Int64
    public init(client: String, action: String, name: String, bytes: Int64) { self.client = client; self.action = action; self.name = name; self.bytes = bytes }
}

/// A small HTTP + WebDAV file server on Network.framework. Serves `root` to browsers on the same network.
public final class FileServer: @unchecked Sendable {
    public let root: URL
    public let options: FileServerOptions
    public private(set) var port: UInt16 = 0
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "nexnet.fileserver", attributes: .concurrent)
    private let lock = NSLock()
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var tokens: Set<String> = []
    private var lastActivity = Date()
    private var davLocks: [String: String] = [:]
    public var onLog: (@Sendable (TransferLogEntry) -> Void)?
    public var onStateChange: (@Sendable (String?) -> Void)?

    public init(root: URL, options: FileServerOptions) {
        self.root = root
        self.options = options
    }

    public var idleSeconds: TimeInterval { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(lastActivity) }
    public var activeConnections: Int { lock.lock(); defer { lock.unlock() }; return connections.count }

    /// Starts listening; tries the chosen port, then the next ten, then any free port.
    public func start() async throws -> UInt16 {
        var candidates: [UInt16] = (0..<10).map { options.port &+ $0 }
        candidates.append(0)
        var lastError: Error?
        for p in candidates {
            do {
                let actual = try await listen(on: p)
                port = actual
                return actual
            } catch { lastError = error }
        }
        throw lastError ?? NetError("Couldn't start the server.")
    }

    private func listen(on port: UInt16) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.includePeerToPeer = false
        let l = try NWListener(using: params, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        return try await withCheckedThrowingContinuation { cont in
            let once = OnceFlag()
            l.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.set() { self?.listener = l; cont.resume(returning: l.port?.rawValue ?? port) }
                case .failed(let e):
                    if once.set() { l.cancel(); cont.resume(throwing: e) } else { self?.onStateChange?("The server stopped: \(e.localizedDescription)") }
                case .waiting(let e):
                    if once.set() { l.cancel(); cont.resume(throwing: e) }
                default: break
                }
            }
            l.start(queue: queue)
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        lock.lock(); let all = connections.values; connections = [:]; lock.unlock()
        all.forEach { $0.cancel() }
    }

    private func touch() { lock.lock(); lastActivity = Date(); lock.unlock() }

    private func accept(_ c: NWConnection) {
        lock.lock(); connections[ObjectIdentifier(c)] = c; lock.unlock()
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            switch state {
            case .failed, .cancelled:
                self.lock.lock(); self.connections[ObjectIdentifier(c)] = nil; self.lock.unlock()
            default: break
            }
        }
        c.start(queue: queue)
        Task { await self.serve(c) }
    }

    private func clientName(_ c: NWConnection) -> String {
        if case .hostPort(let h, _) = c.endpoint {
            switch h {
            case .ipv4(let a): return IPAddress(bytes: Array(a.rawValue))?.description ?? "\(h)"
            case .ipv6(let a): return IPAddress(bytes: Array(a.rawValue))?.description ?? "\(h)"
            default: return "\(h)"
            }
        }
        return "client"
    }

    // MARK: Request loop

    /// Bytes read past the end of the current request (pipelining / keep-alive).
    final class Buffer { var data = Data() }

    private func serve(_ c: NWConnection) async {
        let buf = Buffer()
        defer { c.cancel() }
        while true {
            // Read a head.
            var headEnd: Data.Index?
            while true {
                if let e = HTTPRequestHead.headEnd(in: buf.data) { headEnd = e; break }
                if buf.data.count > 64 * 1024 { _ = try? await respond(c, 431, text: "Header too large", keepAlive: false); return }
                guard let (d, complete) = try? await c.receiveData(), let d, !d.isEmpty else { return }
                buf.data.append(d)
                if complete && HTTPRequestHead.headEnd(in: buf.data) == nil { return }
            }
            guard let end = headEnd, let head = HTTPRequestHead.parse(buf.data[buf.data.startIndex..<end]) else {
                _ = try? await respond(c, 400, text: "Bad request", keepAlive: false); return
            }
            buf.data = Data(buf.data[end...])
            touch()
            let keep: Bool
            do {
                keep = try await handle(head, c, buf) && head.keepAlive
            } catch {
                NexLog.error("fileserver", "\(head.method) \(head.path): \(error.localizedDescription)")
                return
            }
            if !keep { return }
        }
    }

    // MARK: Body reading

    /// Streams the request body to `sink`. Returns the byte count.
    private func readBody(_ head: HTTPRequestHead, _ c: NWConnection, _ buf: Buffer, sink: (Data) throws -> Void) async throws -> Int64 {
        var total: Int64 = 0
        if head.isChunked {
            var dec = ChunkedDecoder()
            var pending = buf.data
            buf.data = Data()
            while true {
                let (body, rest) = try dec.feed(pending)
                if !body.isEmpty { try sink(body); total += Int64(body.count) }
                if dec.isDone { buf.data = rest; return total }
                guard let (d, _) = try await c.receiveData(), let d, !d.isEmpty else { throw NetError("Upload cut short") }
                pending = d
                touch()
            }
        }
        var remaining = head.contentLength ?? 0
        if !buf.data.isEmpty {
            let take = Int(min(Int64(buf.data.count), remaining))
            if take > 0 { try sink(buf.data.prefix(take)); total += Int64(take); remaining -= Int64(take) }
            buf.data = Data(buf.data.dropFirst(take))
        }
        while remaining > 0 {
            guard let (d, _) = try await c.receiveData(max: Int(min(remaining, 1 << 20))), let d, !d.isEmpty else { throw NetError("Upload cut short") }
            let take = Int(min(Int64(d.count), remaining))
            try sink(d.prefix(take))
            total += Int64(take); remaining -= Int64(take)
            if d.count > take { buf.data.append(d.dropFirst(take)) }
            touch()
        }
        return total
    }

    private func discardBody(_ head: HTTPRequestHead, _ c: NWConnection, _ buf: Buffer) async throws {
        _ = try await readBody(head, c, buf) { _ in }
    }

    // MARK: Responses

    @discardableResult
    private func respond(_ c: NWConnection, _ code: Int, text: String, type: String = "text/plain; charset=utf-8",
                         headers extra: [(String, String)] = [], keepAlive: Bool = true, headOnly: Bool = false) async throws -> Bool {
        let body = Data(text.utf8)
        var h: [(String, String)] = [("Content-Type", type), ("Content-Length", "\(body.count)"), ("Cache-Control", "no-store"),
                                     ("Connection", keepAlive ? "keep-alive" : "close"), ("Server", "NexUtility")]
        h += extra
        try await c.sendData(HTTPStatus.head(code, headers: h) + (headOnly ? Data() : body))
        return keepAlive
    }

    private func json(_ c: NWConnection, _ obj: Any, code: Int = 200) async throws -> Bool {
        let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        return try await respond(c, code, text: String(decoding: d, as: UTF8.self), type: "application/json")
    }

    // MARK: Auth

    private func authorized(_ head: HTTPRequestHead) -> Bool {
        guard !options.pin.isEmpty else { return true }
        if let cookie = head.header("cookie") {
            for part in cookie.split(separator: ";") {
                let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
                if kv.count == 2, kv[0] == "nexauth" { lock.lock(); let ok = tokens.contains(String(kv[1])); lock.unlock(); if ok { return true } }
            }
        }
        if let auth = head.header("authorization"), auth.lowercased().hasPrefix("basic "),
           let d = Data(base64Encoded: String(auth.dropFirst(6)).trimmingCharacters(in: .whitespaces)) {
            let s = String(decoding: d, as: UTF8.self)
            if let colon = s.firstIndex(of: ":"), String(s[s.index(after: colon)...]) == options.pin { return true }
        }
        return false
    }

    /// Constant-time comparison for the PIN.
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    // MARK: Routing

    private func handle(_ head: HTTPRequestHead, _ c: NWConnection, _ buf: Buffer) async throws -> Bool {
        let path = head.path
        let isDAV = path == "/dav" || path.hasPrefix("/dav/")
        let writes: Set<String> = ["PUT", "DELETE", "MKCOL", "MOVE", "COPY", "PROPPATCH", "LOCK", "UNLOCK", "POST"]

        if path == "/api/login", head.method == "POST" {
            var body = Data()
            _ = try await readBody(head, c, buf) { if body.count < 4096 { body.append($0) } }
            let form = HTTPRequestHead(method: "GET", target: "/?" + String(decoding: body, as: UTF8.self), version: "HTTP/1.1", headers: [:]).query
            if Self.same(form["pin"] ?? "", options.pin) {
                let token = UUID().uuidString
                lock.lock(); tokens.insert(token); lock.unlock()
                return try await respond(c, 302, text: "", headers: [("Location", "/"), ("Set-Cookie", "nexauth=\(token); Path=/; HttpOnly; SameSite=Strict")])
            }
            try await Task.sleep(nanoseconds: 600_000_000) // slow down guessing
            return try await respond(c, 200, text: WebPage.login(error: true), type: "text/html; charset=utf-8")
        }

        if !authorized(head) {
            try await discardBody(head, c, buf)
            if isDAV || path.hasPrefix("/api/") || path.hasPrefix("/up/") || path.hasPrefix("/dl/") || path.hasPrefix("/zip/") {
                return try await respond(c, 401, text: "PIN required", headers: [("WWW-Authenticate", "Basic realm=\"NexUtility\", charset=\"UTF-8\"")])
            }
            return try await respond(c, 200, text: WebPage.login(error: false), type: "text/html; charset=utf-8")
        }

        if options.readOnly, writes.contains(head.method), !(isDAV && ["LOCK", "UNLOCK"].contains(head.method)) {
            try await discardBody(head, c, buf)
            return try await respond(c, 403, text: "This share is read-only.")
        }

        if isDAV {
            guard options.webDAV else { try await discardBody(head, c, buf); return try await respond(c, 404, text: "WebDAV is off.") }
            return try await handleDAV(head, String(path.dropFirst(4)), c, buf)
        }

        switch (head.method, path) {
        case ("GET", "/"), ("HEAD", "/"):
            return try await respond(c, 200, text: WebPage.app(readOnly: options.readOnly, webDAV: options.webDAV), type: "text/html; charset=utf-8", headOnly: head.method == "HEAD")
        case ("GET", "/api/list"):
            return try await list(c, head.query["path"] ?? "/")
        case ("POST", "/api/mkdir"):
            try await discardBody(head, c, buf)
            guard let url = safeFileURL(root: root, relative: head.query["path"] ?? "") else { return try await respond(c, 400, text: "Bad path") }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            log(c, "Created folder", url.lastPathComponent, 0)
            return try await json(c, ["ok": true])
        case ("POST", "/api/rename"):
            try await discardBody(head, c, buf)
            guard let from = safeFileURL(root: root, relative: head.query["path"] ?? ""), let newName = head.query["to"],
                  !newName.isEmpty, !newName.contains("/"), newName != "..", from.path != root.path else { return try await respond(c, 400, text: "Bad name") }
            let to = from.deletingLastPathComponent().appendingPathComponent(newName)
            guard !FileManager.default.fileExists(atPath: to.path) else { return try await respond(c, 409, text: "A file with that name exists.") }
            try FileManager.default.moveItem(at: from, to: to)
            log(c, "Renamed", "\(from.lastPathComponent) → \(newName)", 0)
            return try await json(c, ["ok": true])
        case ("POST", "/api/delete"):
            try await discardBody(head, c, buf)
            guard let url = safeFileURL(root: root, relative: head.query["path"] ?? ""), url.standardizedFileURL.path != root.standardizedFileURL.path else {
                return try await respond(c, 400, text: "Bad path")
            }
            try FileManager.default.removeItem(at: url)
            log(c, "Deleted", url.lastPathComponent, 0)
            return try await json(c, ["ok": true])
        default: break
        }
        if head.method == "PUT", path.hasPrefix("/up/") {
            return try await upload(head, String(path.dropFirst(3)), c, buf, overwrite: head.query["overwrite"] == "1")
        }
        if head.method == "GET" || head.method == "HEAD", path.hasPrefix("/dl/") {
            return try await download(head, String(path.dropFirst(3)), c, inline: head.query["inline"] == "1")
        }
        if head.method == "GET", path.hasPrefix("/zip/") {
            return try await zip(String(path.dropFirst(4)), names: head.query["names"].map { $0.components(separatedBy: "\n") }, c)
        }
        try await discardBody(head, c, buf)
        return try await respond(c, 404, text: "Not found")
    }

    private func log(_ c: NWConnection, _ action: String, _ name: String, _ bytes: Int64) {
        onLog?(TransferLogEntry(client: clientName(c), action: action, name: name, bytes: bytes))
    }

    // MARK: Browser API

    private func list(_ c: NWConnection, _ rel: String) async throws -> Bool {
        guard let dir = safeFileURL(root: root, relative: rel) else { return try await respond(c, 400, text: "Bad path") }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return try await respond(c, 404, text: "Folder not found")
        }
        let entries: [[String: Any]] = items.map { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return ["name": u.lastPathComponent, "dir": v?.isDirectory ?? false, "size": v?.fileSize ?? 0,
                    "mtime": (v?.contentModificationDate ?? Date()).timeIntervalSince1970]
        }.sorted { a, b in
            let ad = a["dir"] as? Bool ?? false, bd = b["dir"] as? Bool ?? false
            if ad != bd { return ad }
            return (a["name"] as? String ?? "").localizedStandardCompare(b["name"] as? String ?? "") == .orderedAscending
        }
        var free: Int64 = 0
        if let v = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]) { free = v.volumeAvailableCapacityForImportantUsage ?? 0 }
        return try await json(c, ["path": rel, "items": entries, "free": free, "readOnly": options.readOnly])
    }

    private func upload(_ head: HTTPRequestHead, _ rel: String, _ c: NWConnection, _ buf: Buffer, overwrite: Bool) async throws -> Bool {
        guard let dest = safeFileURL(root: root, relative: rel), !rel.hasSuffix("/"), dest.standardizedFileURL.path != root.standardizedFileURL.path else {
            try await discardBody(head, c, buf); return try await respond(c, 400, text: "Bad path")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        var final = dest
        if fm.fileExists(atPath: dest.path), !overwrite { final = NexPaths.uniqueURL(in: dest.deletingLastPathComponent(), fileName: dest.lastPathComponent) }
        // Write to a temp file next to the target, move into place only when complete.
        let temp = dest.deletingLastPathComponent().appendingPathComponent(".nexupload-\(UUID().uuidString)")
        guard fm.createFile(atPath: temp.path, contents: nil) else { try await discardBody(head, c, buf); return try await respond(c, 500, text: "Can't write here") }
        let handle = try FileHandle(forWritingTo: temp)
        let bytes: Int64
        do {
            bytes = try await readBody(head, c, buf) { try handle.write(contentsOf: $0) }
            try handle.close()
        } catch {
            try? handle.close(); try? fm.removeItem(at: temp)
            throw error
        }
        if overwrite, fm.fileExists(atPath: final.path) { _ = try fm.replaceItemAt(final, withItemAt: temp) } else { try fm.moveItem(at: temp, to: final) }
        log(c, "Uploaded", final.lastPathComponent, bytes)
        return try await json(c, ["ok": true, "name": final.lastPathComponent, "size": bytes], code: 201)
    }

    private func download(_ head: HTTPRequestHead, _ rel: String, _ c: NWConnection, inline: Bool) async throws -> Bool {
        guard let url = safeFileURL(root: root, relative: rel) else { return try await respond(c, 400, text: "Bad path") }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { return try await respond(c, 404, text: "Not found") }
        return try await sendFile(url, head: head, c, inline: inline, logIt: true)
    }

    private func sendFile(_ url: URL, head: HTTPRequestHead, _ c: NWConnection, inline: Bool, logIt: Bool) async throws -> Bool {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modified = attrs[.modificationDate] as? Date ?? Date()
        let etag = "\"\(size)-\(Int(modified.timeIntervalSince1970))\""
        let range: ClosedRange<Int64>?
        do { range = try parseByteRange(head.header("range"), size: size) } catch {
            return try await respond(c, 416, text: "Range not satisfiable", headers: [("Content-Range", "bytes */\(size)")])
        }
        let start = range?.lowerBound ?? 0
        let length = range.map { $0.upperBound - $0.lowerBound + 1 } ?? size
        let encodedName = url.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "file"
        var h: [(String, String)] = [("Content-Type", MimeType.of(url.lastPathComponent)), ("Content-Length", "\(length)"), ("Accept-Ranges", "bytes"),
                                     ("ETag", etag), ("Last-Modified", Self.httpDate(modified)), ("Connection", "keep-alive"), ("Server", "NexUtility"),
                                     ("Content-Disposition", "\(inline ? "inline" : "attachment"); filename*=UTF-8''\(encodedName)")]
        if let range { h.append(("Content-Range", "bytes \(range.lowerBound)-\(range.upperBound)/\(size)")) }
        try await c.sendData(HTTPStatus.head(range == nil ? 200 : 206, headers: h))
        if head.method == "HEAD" { return true }
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        try fh.seek(toOffset: UInt64(start))
        var left = length
        while left > 0 {
            try Task.checkCancellation()
            let chunk = try fh.read(upToCount: Int(min(left, 512 * 1024))) ?? Data()
            guard !chunk.isEmpty else { break }
            try await c.sendData(chunk)
            left -= Int64(chunk.count)
            touch()
        }
        if logIt && range == nil { log(c, "Downloaded", url.lastPathComponent, length) }
        return true
    }

    /// Streams a folder (or chosen names inside it) as a zip.
    private func zip(_ rel: String, names: [String]?, _ c: NWConnection) async throws -> Bool {
        guard let base = safeFileURL(root: root, relative: rel) else { return try await respond(c, 400, text: "Bad path") }
        let fm = FileManager.default
        var tops: [URL] = []
        if let names, !names.isEmpty {
            tops = names.compactMap { n in n.isEmpty || n.contains("/") || n == ".." ? nil : base.appendingPathComponent(n) }.filter { fm.fileExists(atPath: $0.path) }
        } else {
            tops = [base]
        }
        guard !tops.isEmpty else { return try await respond(c, 404, text: "Nothing to download") }
        let zipName = (tops.count == 1 ? (tops[0].path == root.path ? "NexUtility" : tops[0].lastPathComponent) : base.path == root.path ? "NexUtility" : base.lastPathComponent) + ".zip"
        let encoded = zipName.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "files.zip"
        try await c.sendData(HTTPStatus.head(200, headers: [("Content-Type", "application/zip"), ("Connection", "close"), ("Server", "NexUtility"),
                                                             ("Content-Disposition", "attachment; filename*=UTF-8''\(encoded)")]))
        var writer = ZipStreamWriter()
        var total: Int64 = 0
        for top in tops {
            let prefix = top.path == root.path ? "" : top.lastPathComponent
            var isDir: ObjCBool = false
            fm.fileExists(atPath: top.path, isDirectory: &isDir)
            var files: [(URL, String, Bool)] = []
            if isDir.boolValue {
                if !prefix.isEmpty { files.append((top, prefix, true)) }
                let e = fm.enumerator(at: top, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
                while let u = e?.nextObject() as? URL {
                    let relPath = String(u.standardizedFileURL.path.dropFirst(top.standardizedFileURL.path.count + 1))
                    let name = prefix.isEmpty ? relPath : prefix + "/" + relPath
                    files.append((u, name, (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false))
                }
            } else {
                files.append((top, top.lastPathComponent, false))
            }
            for (u, name, dir) in files {
                try Task.checkCancellation()
                let mod = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                try await c.sendData(writer.localHeader(name: name, modified: mod, isDirectory: dir))
                if dir { continue }
                var crc = CRC32()
                var size: UInt64 = 0
                if let fh = try? FileHandle(forReadingFrom: u) {
                    while let chunk = try fh.read(upToCount: 512 * 1024), !chunk.isEmpty {
                        crc.update(chunk)
                        size += UInt64(chunk.count)
                        try await c.sendData(chunk)
                        touch()
                    }
                    try? fh.close()
                }
                try await c.sendData(writer.finishFile(crc: crc.value, size: size))
                total += Int64(size)
            }
        }
        try await c.sendData(writer.finish(), final: true)
        log(c, "Downloaded", zipName, total)
        return false
    }

    static func httpDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f.string(from: d)
    }

    // MARK: WebDAV (class 1 + fake locks so Finder and Windows mount read-write)

    private func handleDAV(_ head: HTTPRequestHead, _ rel: String, _ c: NWConnection, _ buf: Buffer) async throws -> Bool {
        let davHeaders: [(String, String)] = [("DAV", "1, 2"), ("MS-Author-Via", "DAV"),
                                              ("Allow", "OPTIONS, GET, HEAD, PUT, DELETE, PROPFIND, PROPPATCH, MKCOL, MOVE, COPY, LOCK, UNLOCK")]
        guard let url = safeFileURL(root: root, relative: rel) else { try await discardBody(head, c, buf); return try await respond(c, 400, text: "Bad path") }
        let fm = FileManager.default
        switch head.method {
        case "OPTIONS":
            try await discardBody(head, c, buf)
            return try await respond(c, 200, text: "", headers: davHeaders)
        case "PROPFIND":
            try await discardBody(head, c, buf)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return try await respond(c, 404, text: "Not found") }
            let depth = head.header("depth") ?? "1"
            var items = [(url, rel)]
            if isDir.boolValue, depth != "0" {
                let kids = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                items += kids.map { ($0, (rel.hasSuffix("/") ? rel : rel + "/") + $0.lastPathComponent) }
            }
            let xml = Self.propfindXML(items.map { ($0.0, "/dav" + ($0.1.hasPrefix("/") ? $0.1 : "/" + $0.1)) })
            return try await respond(c, 207, text: xml, type: "application/xml; charset=utf-8", headers: davHeaders)
        case "PROPPATCH":
            try await discardBody(head, c, buf)
            let href = "/dav" + (rel.hasPrefix("/") ? rel : "/" + rel)
            let xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\"><D:response><D:href>\(Self.xmlEscape(Self.hrefEncode(href)))</D:href><D:propstat><D:prop/><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>"
            return try await respond(c, 207, text: xml, type: "application/xml; charset=utf-8")
        case "GET", "HEAD":
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return try await respond(c, 404, text: "Not found", headOnly: head.method == "HEAD") }
            if isDir.boolValue { return try await respond(c, 200, text: "Folder", headOnly: head.method == "HEAD") }
            return try await sendFile(url, head: head, c, inline: true, logIt: head.method == "GET")
        case "PUT":
            guard url.path != root.path else { try await discardBody(head, c, buf); return try await respond(c, 405, text: "Not allowed") }
            let existed = fm.fileExists(atPath: url.path)
            _ = try await upload(headWithoutResponse: head, url: url, c, buf)
            return try await respond(c, existed ? 204 : 201, text: "")
        case "DELETE":
            try await discardBody(head, c, buf)
            guard url.path != root.path, fm.fileExists(atPath: url.path) else { return try await respond(c, 404, text: "Not found") }
            try fm.removeItem(at: url)
            log(c, "Deleted", url.lastPathComponent, 0)
            return try await respond(c, 204, text: "")
        case "MKCOL":
            try await discardBody(head, c, buf)
            guard !fm.fileExists(atPath: url.path) else { return try await respond(c, 405, text: "Exists") }
            guard fm.fileExists(atPath: url.deletingLastPathComponent().path) else { return try await respond(c, 409, text: "Parent missing") }
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            return try await respond(c, 201, text: "")
        case "MOVE", "COPY":
            try await discardBody(head, c, buf)
            guard let dest = head.header("destination"), let destURL = davDestination(dest), destURL.path != root.path else { return try await respond(c, 400, text: "Bad destination") }
            let overwrite = (head.header("overwrite") ?? "T").uppercased() != "F"
            let existed = fm.fileExists(atPath: destURL.path)
            if existed {
                guard overwrite else { return try await respond(c, 412, text: "Exists") }
                try fm.removeItem(at: destURL)
            }
            if head.method == "MOVE" { try fm.moveItem(at: url, to: destURL) } else { try fm.copyItem(at: url, to: destURL) }
            return try await respond(c, existed ? 204 : 201, text: "")
        case "LOCK":
            try await discardBody(head, c, buf)
            let token = "opaquelocktoken:\(UUID().uuidString)"
            lock.lock(); davLocks[url.path] = token; lock.unlock()
            let href = "/dav" + (rel.hasPrefix("/") ? rel : "/" + rel)
            let xml = """
            <?xml version="1.0" encoding="utf-8"?><D:prop xmlns:D="DAV:"><D:lockdiscovery><D:activelock><D:locktype><D:write/></D:locktype><D:lockscope><D:exclusive/></D:lockscope><D:depth>0</D:depth><D:timeout>Second-3600</D:timeout><D:locktoken><D:href>\(token)</D:href></D:locktoken><D:lockroot><D:href>\(Self.xmlEscape(Self.hrefEncode(href)))</D:href></D:lockroot></D:activelock></D:lockdiscovery></D:prop>
            """
            return try await respond(c, 200, text: xml, type: "application/xml; charset=utf-8", headers: [("Lock-Token", "<\(token)>")])
        case "UNLOCK":
            try await discardBody(head, c, buf)
            lock.lock(); davLocks[url.path] = nil; lock.unlock()
            return try await respond(c, 204, text: "")
        default:
            try await discardBody(head, c, buf)
            return try await respond(c, 405, text: "Method not allowed", headers: davHeaders)
        }
    }

    private func upload(headWithoutResponse head: HTTPRequestHead, url: URL, _ c: NWConnection, _ buf: Buffer) async throws -> Int64 {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = url.deletingLastPathComponent().appendingPathComponent(".nexupload-\(UUID().uuidString)")
        fm.createFile(atPath: temp.path, contents: nil)
        let handle = try FileHandle(forWritingTo: temp)
        do {
            let n = try await readBody(head, c, buf) { try handle.write(contentsOf: $0) }
            try handle.close()
            if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: temp) } else { try fm.moveItem(at: temp, to: url) }
            if n > 0 { log(c, "Uploaded", url.lastPathComponent, n) }
            return n
        } catch {
            try? handle.close(); try? fm.removeItem(at: temp)
            throw error
        }
    }

    private func davDestination(_ header: String) -> URL? {
        let path: String
        if let u = URL(string: header), u.scheme != nil { path = u.path } else { path = header }
        let decoded = path.removingPercentEncoding ?? path
        guard decoded == "/dav" || decoded.hasPrefix("/dav/") else { return nil }
        return safeFileURL(root: root, relative: String(decoded.dropFirst(4)))
    }

    static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func hrefEncode(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#[]@!$&'()*+,;=")
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }

    static func propfindXML(_ items: [(URL, String)]) -> String {
        var s = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<D:multistatus xmlns:D=\"DAV:\">\n"
        let iso = ISO8601DateFormatter()
        for (url, hrefRaw) in items {
            let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey])
            let dir = v?.isDirectory ?? false
            var href = hrefRaw
            if dir && !href.hasSuffix("/") { href += "/" }
            let mod = v?.contentModificationDate ?? Date()
            s += "<D:response><D:href>\(xmlEscape(hrefEncode(href)))</D:href><D:propstat><D:prop>"
            s += "<D:displayname>\(xmlEscape(url.lastPathComponent))</D:displayname>"
            s += "<D:getlastmodified>\(httpDate(mod))</D:getlastmodified>"
            s += "<D:creationdate>\(iso.string(from: v?.creationDate ?? mod))</D:creationdate>"
            if dir {
                s += "<D:resourcetype><D:collection/></D:resourcetype>"
            } else {
                s += "<D:resourcetype/><D:getcontentlength>\(v?.fileSize ?? 0)</D:getcontentlength><D:getcontenttype>\(MimeType.of(url.lastPathComponent))</D:getcontenttype>"
                s += "<D:getetag>\"\(v?.fileSize ?? 0)-\(Int(mod.timeIntervalSince1970))\"</D:getetag>"
            }
            s += "<D:supportedlock><D:lockentry><D:lockscope><D:exclusive/></D:lockscope><D:locktype><D:write/></D:locktype></D:lockentry></D:supportedlock>"
            s += "</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>\n"
        }
        return s + "</D:multistatus>\n"
    }
}
