import Testing
import Foundation
import Network
@testable import NexNet

@Suite struct HTTPCoreTests {
    @Test func requestHead() throws {
        let raw = "GET /api/list?path=%2FPhotos%20A&x=a+b HTTP/1.1\r\nHost: 10.0.0.2:8080\r\nConnection: close\r\nX-A: 1\r\nx-a: 2\r\n\r\nBODY"
        let data = Data(raw.utf8)
        let end = try #require(HTTPRequestHead.headEnd(in: data))
        let h = try #require(HTTPRequestHead.parse(data[..<end]))
        #expect(h.method == "GET" && h.path == "/api/list")
        #expect(h.query["path"] == "/Photos A" && h.query["x"] == "a b")
        #expect(h.header("x-a") == "1, 2")
        #expect(!h.keepAlive)
        #expect(HTTPRequestHead.parse(Data("NONSENSE\r\n\r\n".utf8)) == nil)
        #expect(HTTPRequestHead.headEnd(in: Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)) == nil)
        let put = HTTPRequestHead.parse(Data("put /up/a.txt HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8))
        #expect(put?.method == "PUT" && put?.isChunked == true && put?.keepAlive == true)
    }

    @Test func chunkedBodyInPieces() throws {
        let wire = Data("5\r\nhello\r\n7;ext=1\r\n, world\r\n0\r\n\r\nNEXT".utf8)
        var dec = ChunkedDecoder()
        var body = Data(), rest = Data()
        // Feed one byte at a time: the decoder must keep state across calls.
        for i in wire.indices {
            let r = try dec.feed(wire[i...i])
            body.append(r.body)
            if dec.isDone { rest = Data(wire[(i + 1)...]); break }
        }
        #expect(String(decoding: body, as: UTF8.self) == "hello, world")
        #expect(String(decoding: rest, as: UTF8.self) == "NEXT")
        var bad = ChunkedDecoder()
        expectThrows(NetError.self) { _ = try bad.feed(Data("zz\r\n".utf8)) }
    }

    @Test func byteRanges() throws {
        let v8 = try parseByteRange(nil, size: 100)
        #expect(v8 == nil)
        let v9 = try parseByteRange("bytes=0-9", size: 100)
        #expect(v9 == 0...9)
        let v10 = try parseByteRange("bytes=90-", size: 100)
        #expect(v10 == 90...99)
        let v11 = try parseByteRange("bytes=-10", size: 100)
        #expect(v11 == 90...99)
        let v12 = try parseByteRange("bytes=50-500", size: 100)
        #expect(v12 == 50...99)
        expectThrows(NetError.self) { _ = try parseByteRange("bytes=100-", size: 100) }
        expectThrows(NetError.self) { _ = try parseByteRange("bytes=9-3", size: 100) }
    }

    @Test func pathSafety() {
        let root = URL(fileURLWithPath: "/tmp/share")
        #expect(safeFileURL(root: root, relative: "/a/b.txt")?.path == "/tmp/share/a/b.txt")
        #expect(safeFileURL(root: root, relative: "/")?.path == "/tmp/share")
        #expect(safeFileURL(root: root, relative: "./x") != nil)
        #expect(safeFileURL(root: root, relative: "../etc/passwd") == nil)
        #expect(safeFileURL(root: root, relative: "a/../../b") == nil)
        #expect(MimeType.of("Movie.MP4") == "video/mp4")
        #expect(MimeType.of("notes.txt").hasPrefix("text/plain"))
    }

    @Test func crc32() {
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF43926)
        var c = CRC32(); c.update(Data("1234".utf8)); c.update(Data("56789".utf8))
        #expect(c.value == 0xCBF43926)
    }

    @Test func zipStructure() {
        var z = ZipStreamWriter()
        var out = Data()
        out += z.localHeader(name: "Folder", modified: Date(), isDirectory: true)
        let content = Data("hello zip".utf8)
        out += z.localHeader(name: "Folder/hello.txt", modified: Date())
        out += content
        out += z.finishFile(crc: CRC32.checksum(content), size: UInt64(content.count))
        out += z.finish()
        let b = [UInt8](out)
        #expect(Array(b.prefix(4)) == [0x50, 0x4B, 0x03, 0x04])
        let eocd = b.count - 22
        #expect(Array(b[eocd..<(eocd + 4)]) == [0x50, 0x4B, 0x05, 0x06])
        #expect(UInt16(b[eocd + 10]) | UInt16(b[eocd + 11]) << 8 == 2) // two entries
        #expect(z.offset == UInt64(b.count))
        // Central directory offset points at a central header.
        let cdStart = Int(UInt32(b[eocd + 16]) | UInt32(b[eocd + 17]) << 8 | UInt32(b[eocd + 18]) << 16 | UInt32(b[eocd + 19]) << 24)
        #expect(Array(b[cdStart..<(cdStart + 4)]) == [0x50, 0x4B, 0x01, 0x02])
        #expect(out.range(of: content) != nil)
    }
}

/// Minimal HTTP/1.1 client over a raw TCP connection (no ATS, exact request bytes).
private func rawHTTP(_ port: UInt16, _ request: String, body: Data = Data()) async throws -> (status: Int, headers: [String: String], body: Data) {
    let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    c.start(queue: DispatchQueue(label: "test.http"))
    defer { c.cancel() }
    // Hard stop: a blocked receive can't hang the whole test run.
    DispatchQueue.global().asyncAfter(deadline: .now() + 10) { c.cancel() }
    try await c.sendData(Data(request.utf8) + body)
    var all = Data()
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
        guard let (d, complete) = try? await c.receiveData() else { break }
        if let d { all.append(d) }
        if complete || d == nil || d?.isEmpty == true { break }
    }
    guard let end = HTTPRequestHead.headEnd(in: all) else { return (0, [:], all) }
    let head = String(decoding: all[..<end], as: UTF8.self).components(separatedBy: "\r\n")
    let status = Int(head.first?.split(separator: " ").dropFirst().first ?? "") ?? 0
    var headers: [String: String] = [:]
    for line in head.dropFirst() { if let c = line.firstIndex(of: ":") { headers[line[..<c].lowercased()] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces) } }
    return (status, headers, Data(all[end...]))
}

@Suite(.serialized, .timeLimit(.minutes(2))) struct FileServerLoopbackTests {
    func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nexnet-share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func uploadListDownload() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var o = FileServerOptions(); o.port = 0
        let server = FileServer(root: root, options: o)
        let port = try await server.start()
        defer { server.stop() }
        #expect(port > 0)

        let payload = Data("hello from the test".utf8)
        let up = try await rawHTTP(port, "PUT /up/Docs/hello.txt HTTP/1.1\r\nHost: x\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n", body: payload)
        #expect(up.status == 201)
        let v13 = try Data(contentsOf: root.appendingPathComponent("Docs/hello.txt"))
        #expect(v13 == payload)

        // Chunked upload of a second copy gets a unique name.
        let chunked = Data("6\r\nchunky\r\n0\r\n\r\n".utf8)
        let up2 = try await rawHTTP(port, "PUT /up/Docs/hello.txt HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n", body: chunked)
        #expect(up2.status == 201)

        let list = try await rawHTTP(port, "GET /api/list?path=%2FDocs HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        #expect(list.status == 200)
        let json = try #require(try JSONSerialization.jsonObject(with: list.body) as? [String: Any])
        let names = (json["items"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        #expect(names.count == 2 && names.contains("hello.txt"))

        let dl = try await rawHTTP(port, "GET /dl/Docs/hello.txt HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        #expect(dl.status == 200 && dl.body == payload)
        let part = try await rawHTTP(port, "GET /dl/Docs/hello.txt HTTP/1.1\r\nHost: x\r\nRange: bytes=0-4\r\nConnection: close\r\n\r\n")
        #expect(part.status == 206 && String(decoding: part.body, as: UTF8.self) == "hello")
        #expect(part.headers["content-range"] == "bytes 0-4/\(payload.count)")

        let traversal = try await rawHTTP(port, "GET /dl/%2E%2E/%2E%2E/etc/hosts HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        #expect(traversal.status == 400)
        let missing = try await rawHTTP(port, "GET /dl/nope.txt HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        #expect(missing.status == 404)

        let zip = try await rawHTTP(port, "GET /zip/Docs HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        #expect(zip.status == 200 && zip.body.prefix(2) == Data("PK".utf8))

        let page = try await rawHTTP(port, "GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        #expect(page.status == 200 && String(decoding: page.body, as: UTF8.self).contains("<html"))
    }

    @Test func pinAndReadOnly() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("x".utf8).write(to: root.appendingPathComponent("a.txt"))
        var o = FileServerOptions(); o.port = 0; o.pin = "4821"; o.readOnly = true
        let server = FileServer(root: root, options: o)
        let port = try await server.start()
        defer { server.stop() }

        let denied = try await rawHTTP(port, "GET /api/list HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        #expect(denied.status == 401)
        let auth = "Authorization: Basic " + Data("me:4821".utf8).base64EncodedString()
        let ok = try await rawHTTP(port, "GET /api/list HTTP/1.1\r\nHost: x\r\n\(auth)\r\nConnection: close\r\n\r\n")
        #expect(ok.status == 200)
        let wrong = "Authorization: Basic " + Data("me:0000".utf8).base64EncodedString()
        let v14 = try await rawHTTP(port, "GET /dl/a.txt HTTP/1.1\r\nHost: x\r\n\(wrong)\r\nConnection: close\r\n\r\n").status
        #expect(v14 == 401)

        let login = try await rawHTTP(port, "POST /api/login HTTP/1.1\r\nHost: x\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 8\r\nConnection: close\r\n\r\n", body: Data("pin=4821".utf8))
        #expect(login.status == 302)
        let cookie = try #require(login.headers["set-cookie"]?.split(separator: ";").first.map(String.init))
        let withCookie = try await rawHTTP(port, "GET /dl/a.txt HTTP/1.1\r\nHost: x\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n")
        #expect(withCookie.status == 200 && withCookie.body == Data("x".utf8))

        let put = try await rawHTTP(port, "PUT /up/b.txt HTTP/1.1\r\nHost: x\r\n\(auth)\r\nContent-Length: 1\r\nConnection: close\r\n\r\n", body: Data("y".utf8))
        #expect(put.status == 403)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("b.txt").path))
    }

    @Test func webDAVBasics() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var o = FileServerOptions(); o.port = 0
        let server = FileServer(root: root, options: o)
        let port = try await server.start()
        defer { server.stop() }
        let v15 = try await rawHTTP(port, "MKCOL /dav/New HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n").status
        #expect(v15 == 201)
        let v16 = try await rawHTTP(port, "PUT /dav/New/n.txt HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\nConnection: close\r\n\r\n", body: Data("hi".utf8)).status
        #expect(v16 == 201)
        let find = try await rawHTTP(port, "PROPFIND /dav/New HTTP/1.1\r\nHost: x\r\nDepth: 1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        #expect(find.status == 207)
        #expect(String(decoding: find.body, as: UTF8.self).contains("n.txt"))
        let v17 = try await rawHTTP(port, "DELETE /dav/New/n.txt HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n").status
        #expect(v17 == 204)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("New/n.txt").path))
    }
}

@Suite(.timeLimit(.minutes(1))) struct LoopbackProbeTests {
    /// A real TCP connect to a listener on this device: open vs refused.
    @Test func tcpProbeAgainstLocalListener() async throws {
        let root = FileManager.default.temporaryDirectory
        var o = FileServerOptions(); o.port = 0
        let server = FileServer(root: root, options: o)
        let port = try await server.start()
        defer { server.stop() }
        let (open, _) = await TCPProbe.connect(host: "127.0.0.1", port: port, timeout: 3)
        if case .open = open {} else { Issue.record("expected open, got \(open)") }
        let (closed, _) = await TCPProbe.connect(host: "127.0.0.1", port: 1, timeout: 3)
        if case .open = closed { Issue.record("port 1 should not be open") }
    }
}
