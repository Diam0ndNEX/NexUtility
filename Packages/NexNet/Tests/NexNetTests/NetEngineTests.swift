import Testing
import Foundation
@testable import NexNet

@Suite struct IPAddressTests {
    @Test func parseAndFormat() {
        #expect(IPAddress("192.168.1.10")?.description == "192.168.1.10")
        #expect(IPAddress("2001:db8::1")?.description == "2001:db8::1")
        #expect(IPAddress("[::1]")?.isLoopback == true)
        #expect(IPAddress("fe80::1%en0")?.isLinkLocal == true)
        #expect(IPAddress("300.1.1.1") == nil)
        #expect(IPAddress("example.com") == nil)
        #expect(IPAddress("10.0.0.1")?.isPrivate == true)
        #expect(IPAddress("100.64.3.2")?.isCGNAT == true)
        #expect(IPAddress("2a00:1450::1")?.isGlobalV6 == true)
        #expect(IPAddress("8.8.8.8")?.isPrivate == false)
    }

    @Test func reverseNames() {
        #expect(IPAddress("1.2.3.4")?.reverseName == "4.3.2.1.in-addr.arpa")
        #expect(IPAddress("2001:db8::1")?.reverseName.hasSuffix("8.b.d.0.1.0.0.2.ip6.arpa") == true)
        #expect(IPAddress("2001:db8::1")?.reverseName.hasPrefix("1.0.0.0.") == true)
    }

    @Test func subnets() throws {
        let s = try #require(IPv4Subnet(cidr: "192.168.1.77/24"))
        #expect(s.description == "192.168.1.0/24")
        #expect(s.hostCount == 254)
        #expect(s.broadcastAddress.description == "192.168.1.255")
        #expect(s.contains(IPAddress("192.168.1.200")!))
        #expect(!s.contains(IPAddress("192.168.2.1")!))
        #expect(s.hosts().count == 254)
        #expect(s.hosts().first?.description == "192.168.1.1")
        let big = IPv4Subnet(address: IPAddress("10.1.2.3")!, prefix: 16)
        let hosts = big.hosts(limit: 512, around: IPAddress("10.1.2.3"))
        #expect(hosts.count == 512)
        #expect(hosts.contains(IPAddress("10.1.2.3")!))
        #expect(IPv4Subnet(address: IPAddress("10.0.0.5")!, netmask: IPAddress("255.255.252.0")!)?.prefix == 22)
        #expect(IPv4Subnet(address: IPAddress("10.0.0.5")!, netmask: IPAddress("255.0.255.0")!) == nil)
        #expect(IPv4Subnet(cidr: "10.0.0.1/33") == nil)
    }

    @Test func cleanHost() {
        #expect(HostResolver.cleanHost(" https://www.apple.com/de/ ") == "www.apple.com")
        #expect(HostResolver.cleanHost("example.com:8080") == "example.com")
        #expect(HostResolver.cleanHost("[2001:db8::1]:443") == "2001:db8::1")
        #expect(HostResolver.cleanHost("2001:db8::1") == "2001:db8::1")
        #expect(HostResolver.cleanHost("example.com.") == "example.com")
    }

    @Test func literalResolvesWithoutNetwork() async throws {
        let ips = try await HostResolver.resolve("127.0.0.1")
        #expect(ips == [IPAddress("127.0.0.1")!])
        await expectThrowsAsync(NetError.self) { _ = try await HostResolver.resolve("::1", prefer: .v4) }
        await expectThrowsAsync(NetError.self) { _ = try await HostResolver.resolve("   ") }
    }

    @Test func timeoutHelper() async throws {
        let v = await withTimeout(0.1, fallback: -1) { try? await Task.sleep(nanoseconds: 2_000_000_000); return 1 }
        #expect(v == -1)
        let w = await withTimeout(2, fallback: -1) { 7 }
        #expect(w == 7)
    }
}

@Suite struct StatsAndFormatTests {
    @Test func latencyStats() {
        let s = LatencyStats(samples: [10, 20, nil, 30, 20])
        #expect(s.sent == 5 && s.received == 4 && s.lost == 1)
        #expect(abs(s.loss - 0.2) < 1e-9)
        #expect(s.min == 10 && s.max == 30 && s.avg == 20 && s.median == 20)
        // |20-10| + |30-20| + |20-30| = 30 over 3 differences
        #expect(s.jitter == 10)
        let empty = LatencyStats(samples: [nil, nil])
        #expect(empty.avg == nil && empty.loss == 1)
        #expect(LatencyStats.percentile([1, 2, 3, 4, 5], 0.5) == 3)
        #expect(LatencyStats.percentile([], 0.5) == nil)
    }

    @Test func formatting() {
        #expect(NetFormat.ms(1.234) == "1.23 ms")
        #expect(NetFormat.ms(12.34) == "12.3 ms")
        #expect(NetFormat.ms(nil) == "–")
        #expect(NetFormat.speed(940_000_000) == "940 Mbps")
        #expect(NetFormat.speed(1_240_000_000) == "1.24 Gbps")
        #expect(NetFormat.duration(65) == "1 min 05 s")
        #expect(NetFormat.duration(3 * 3600 + 120) == "3 h 02 min")
        #expect(NetFormat.csv("a,b") == "\"a,b\"")
        #expect(NetFormat.csv("say \"hi\"") == "\"say \"\"hi\"\"\"")
    }

    @Test func transferTime() {
        // 1 GB at 100 Mbit/s without overhead = 80 s.
        #expect(abs(TransferTime.seconds(bytes: 1e9, bps: 100e6, overhead: 0) - 80) < 1e-9)
        #expect(TransferTime.seconds(bytes: 1e9, bps: 100e6) > 80)
        #expect(TransferTime.seconds(bytes: 1, bps: 0).isInfinite)
    }

    @Test func dataUsageWrap() {
        #expect(DataUsageSnapshot.delta32(100, 150) == 50)
        #expect(DataUsageSnapshot.delta32(UInt64(UInt32.max) - 9, 10) == 20)
        var a = DataUsageSnapshot(); a.wifiIn = 1000; a.date = Date(timeIntervalSince1970: 0)
        var sess = DataUsageSession(start: a)
        var b = a; b.wifiIn = 3000; b.date = Date(timeIntervalSince1970: 2)
        sess.update(b)
        #expect(sess.wifiIn == 2000)
        #expect(sess.rateIn == 1000)
        let snap = DataUsageSnapshot(counters: [.init(name: "en0", received: 5, sent: 6), .init(name: "pdp_ip0", received: 7, sent: 8), .init(name: "utun3", received: 1, sent: 1)])
        #expect(snap.wifiIn == 5 && snap.cellularOut == 8 && snap.vpnIn == 1)
    }

    @Test func interfaceKinds() {
        #expect(InterfaceKind(name: "en0") == .wifi)
        #expect(InterfaceKind(name: "pdp_ip1") == .cellular)
        #expect(InterfaceKind(name: "utun4") == .vpn)
        #expect(InterfaceKind(name: "bridge100") == .hotspot)
        #expect(InterfaceKind(name: "en2") == .wired)
        #expect(InterfaceKind(name: "awdl0") == .other)
    }

    @Test func localInterfacesReadable() {
        // The simulator always has loopback.
        let hasLoopback = Interfaces.addresses().contains { $0.isLoopback }
        #expect(hasLoopback)
    }
}

@Suite struct ICMPTests {
    @Test func checksumKnownVector() {
        // RFC 1071 example words.
        #expect(ICMPPacket.checksum([0x00, 0x01, 0xf2, 0x03, 0xf4, 0xf5, 0xf6, 0xf7]) == ~UInt16(0xddf2))
    }

    @Test func echoRoundTrip() {
        let p = ICMPPacket.echoRequest(v6: false, identifier: 0xBEEF, sequence: 7, payloadSize: 56)
        #expect(p.count == 64)
        #expect(ICMPPacket.checksum(p) == 0) // a valid packet sums to zero
        var reply = p; reply[0] = 0; reply[2] = 0; reply[3] = 0
        let c = ICMPPacket.checksum(reply); reply[2] = UInt8(c >> 8); reply[3] = UInt8(c & 0xFF)
        // With an IPv4 header in front (as Darwin delivers it).
        let ip: [UInt8] = [0x45, 0, 0, 84, 0, 0, 0, 0, 57, 1, 0, 0, 1, 1, 1, 1, 10, 0, 0, 2]
        let parsed = ICMPPacket.parseV4(ip + reply)
        #expect(parsed == ICMPPacket.Parsed(kind: .echoReply, identifier: 0xBEEF, sequence: 7, quotedUDPPort: nil, ttl: 57))
        #expect(ICMPPacket.parseV4(reply)?.identifier == 0xBEEF)
    }

    @Test func timeExceededQuotesOurProbe() {
        let probe = ICMPPacket.echoRequest(v6: false, identifier: 0x1234, sequence: 3, payloadSize: 8)
        let innerIP: [UInt8] = [0x45, 0, 0, 36, 0, 0, 0, 0, 1, 1, 0, 0, 10, 0, 0, 2, 1, 1, 1, 1]
        let icmp: [UInt8] = [11, 0, 0, 0, 0, 0, 0, 0] + innerIP + Array(probe.prefix(8))
        let outer: [UInt8] = [0x45, 0, 0, 0, 0, 0, 0, 0, 254, 1, 0, 0, 192, 168, 1, 1, 10, 0, 0, 2]
        let p = ICMPPacket.parseV4(outer + icmp)
        #expect(p?.kind == .timeExceeded && p?.identifier == 0x1234 && p?.sequence == 3)

        // UDP probe quoted in a port-unreachable.
        let udp: [UInt8] = [0x9C, 0x40, 0x82, 0x9A, 0, 40, 0, 0] // src 40000, dst 33434
        var inner2 = innerIP; inner2[9] = 17
        let unreach: [UInt8] = [3, 3, 0, 0, 0, 0, 0, 0] + inner2 + udp
        let q = ICMPPacket.parseV4(unreach)
        #expect(q?.kind == .unreachable(code: 3) && q?.quotedUDPPort == 33434)
    }

    @Test func v6Parsing() {
        let reply: [UInt8] = [129, 0, 0, 0, 0xAB, 0xCD, 0, 9] + [UInt8](repeating: 0, count: 8)
        #expect(ICMPPacket.parseV6(reply)?.identifier == 0xABCD)
        var te: [UInt8] = [3, 0, 0, 0, 0, 0, 0, 0] + [UInt8](repeating: 0, count: 40)
        te[8 + 6] = 58
        te += [128, 0, 0, 0, 0x11, 0x22, 0, 5]
        let p = ICMPPacket.parseV6(te)
        #expect(p?.kind == .timeExceeded && p?.identifier == 0x1122 && p?.sequence == 5)
        #expect(ICMPPacket.parseV6([1, 2]) == nil)
    }
}

@Suite struct DNSWireTests {
    /// A reply for example.com with a compressed CNAME, A, MX and TXT answer.
    static func sampleReply(id: UInt16, truncated: Bool = false) -> [UInt8] {
        var b: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF), truncated ? 0x83 : 0x81, 0xA0, 0, 1, 0, 4, 0, 0, 0, 0]
        b += try! DNSWire.encodeName("www.example.com") // offset 12
        b += [0, 1, 0, 1]
        // CNAME www → example.com (pointer to offset 16 = "example.com")
        b += [0xC0, 12, 0, 5, 0, 1, 0, 0, 0x0E, 0x10, 0, 2, 0xC0, 16]
        // A example.com 93.184.216.34
        b += [0xC0, 16, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 93, 184, 216, 34]
        // MX 10 mail.example.com
        b += [0xC0, 16, 0, 15, 0, 1, 0, 0, 0, 60, 0, 9, 0, 10, 4] + Array("mail".utf8) + [0xC0, 16]
        // TXT two strings
        b += [0xC0, 16, 0, 16, 0, 1, 0, 0, 0, 60, 0, 12, 5] + Array("hello".utf8) + [5] + Array("world".utf8)
        return b
    }

    @Test func queryEncoding() throws {
        let q = try DNSWire.query(name: "example.com", type: 28, id: 0x1234)
        #expect(Array(q.prefix(4)) == [0x12, 0x34, 0x01, 0x20])
        #expect(q[12] == 7 && Array(q[13..<20]) == Array("example".utf8))
        #expect(Array(q.suffix(11)) == [0, 0, 41, 0x04, 0xD0, 0, 0, 0x80, 0, 0, 0])
        expectThrows(DNSParseError.self) { _ = try DNSWire.encodeName(String(repeating: "a", count: 64) + ".com") }
        expectThrows(DNSParseError.self) { _ = try DNSWire.encodeName("a..b") }
        let v1 = try DNSWire.encodeName(".")
        #expect(v1 == [0])
    }

    @Test func parseCompressedReply() throws {
        let m = try DNSWire.parse(Self.sampleReply(id: 99))
        #expect(m.id == 99 && m.isResponse && m.authenticatedData && !m.truncated)
        #expect(m.questions.first?.name == "www.example.com.")
        #expect(m.answers.map(\.value) == ["example.com.", "93.184.216.34", "10 mail.example.com.", "\"hello\" \"world\""])
        #expect(m.answers[0].ttl == 3600)
        #expect(m.answers[1].typeName == "A")
    }

    @Test func malformedReplies() {
        let full = Self.sampleReply(id: 1)
        expectThrows(DNSParseError.self) { _ = try DNSWire.parse(Array(full.prefix(40))) }
        expectThrows(DNSParseError.self) { _ = try DNSWire.parse([1, 2, 3]) }
        // Pointer loop.
        var loop: [UInt8] = [0, 1, 0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0]
        loop += [0xC0, 12, 0, 1, 0, 1]
        expectThrows(DNSParseError.self) { _ = try DNSWire.parse(loop) }
    }

    @Test func rdataFormats() throws {
        let soa: [UInt8] = try DNSWire.encodeName("ns1.example.com") + DNSWire.encodeName("admin.example.com") + [0, 0, 0, 1, 0, 0, 0x0E, 0x10, 0, 0, 0x07, 0x08, 0, 0x12, 0x75, 0, 0, 0, 0x0E, 0x10]
        let v2 = try DNSWire.rdataText(type: 6, message: soa, start: 0, length: soa.count)
        #expect(v2 == "ns1.example.com. admin.example.com. 1 3600 1800 1209600 3600")
        let caa: [UInt8] = [0, 5] + Array("issue".utf8) + Array("letsencrypt.org".utf8)
        let v3 = try DNSWire.rdataText(type: 257, message: caa, start: 0, length: caa.count)
        #expect(v3 == "0 issue \"letsencrypt.org\"")
        let srv: [UInt8] = [0, 10, 0, 5, 0x14, 0x95] + (try DNSWire.encodeName("sip.example.com"))
        let v4 = try DNSWire.rdataText(type: 33, message: srv, start: 0, length: srv.count)
        #expect(v4 == "10 5 5269 sip.example.com.")
        let https: [UInt8] = [0, 1, 0, 0, 1, 0, 6, 2] + Array("h2".utf8) + [2] + Array("h3".utf8)
        let v5 = try DNSWire.rdataText(type: 65, message: https, start: 0, length: https.count)
        #expect(v5 == "1 . alpn=h2,h3")
        expectThrows(DNSParseError.self) { _ = try DNSWire.rdataText(type: 1, message: [1, 2, 3], start: 0, length: 3) }
    }

    @Test func normalizeForReverse() {
        #expect(DNSClient.normalize("8.8.4.4") == "4.4.8.8.in-addr.arpa")
        #expect(DNSClient.normalize("https://apple.com/x") == "apple.com")
    }
}

@Suite struct ParserTests {
    @Test func asnParsing() {
        let o = ASNLookup.parseOrigin("\"13335 | 1.1.1.0/24 | US | apnic | 2011-08-11\"")
        #expect(o?.asn == 13335 && o?.prefix == "1.1.1.0/24" && o?.country == "US")
        #expect(ASNLookup.parseName("13335 | US | apnic | 2010-07-14 | CLOUDFLARENET, US") == "CLOUDFLARENET, US")
        #expect(ASNLookup.parseOrigin("garbage") == nil)
        #expect(ASNLookup.originName(for: IPAddress("1.2.3.4")!) == "4.3.2.1.origin.asn.cymru.com")
    }

    @Test func emailChecks() {
        #expect(EmailDNS.txtJoined("\"v=spf1 include:_spf.google.com \" \"~all\"") == "v=spf1 include:_spf.google.com ~all")
        #expect(EmailDNS.reviewSPF([]).first?.level == .bad)
        #expect(EmailDNS.reviewSPF(["v=spf1 -all"]).first?.title.contains("strict") == true)
        #expect(EmailDNS.reviewSPF(["v=spf1 +all"]).first?.level == .bad)
        #expect(EmailDNS.reviewSPF(["v=spf1 a -all", "v=spf1 mx -all"]).first?.title == "Several SPF records")
        let many = "v=spf1 " + (1...11).map { "include:s\($0).example.com" }.joined(separator: " ") + " -all"
        let tooMany = EmailDNS.reviewSPF([many]).contains { $0.title.contains("11 DNS lookups") }
        #expect(tooMany)
        #expect(EmailDNS.reviewDMARC(nil).first?.level == .bad)
        #expect(EmailDNS.reviewDMARC("v=DMARC1; p=reject; rua=mailto:x@example.com").first?.level == .good)
        #expect(EmailDNS.reviewDMARC("v=DMARC1; p=none").first?.level == .warning)
        let partial = EmailDNS.reviewDMARC("v=DMARC1; p=quarantine; pct=50").contains { $0.title.contains("50%") }
        #expect(partial)
    }

    @Test func whoisText() {
        let text = """
        Domain Name: EXAMPLE.COM
        Registrar: Example Registrar, Inc.
        Creation Date: 1995-08-14T04:00:00Z
        Registry Expiry Date: 2030-08-13T04:00:00Z
        Name Server: A.IANA-SERVERS.NET
        Name Server: B.IANA-SERVERS.NET
        Domain Status: clientDeleteProhibited https://icann.org/epp#clientDeleteProhibited
        Registrar Abuse Contact Email: abuse@example.com
        Registrar WHOIS Server: whois.example-registrar.com
        """
        let r = WhoisClient.parseWhoisText(text, query: "example.com", kind: .domain, source: "whois.verisign-grs.com")
        #expect(r.registrar == "Example Registrar, Inc.")
        #expect(r.nameServers == ["a.iana-servers.net", "b.iana-servers.net"])
        #expect(r.status == ["clientDeleteProhibited"])
        #expect(r.abuse == "abuse@example.com")
        let cal = Calendar(identifier: .gregorian)
        #expect(r.created.map { cal.component(.year, from: $0) } == 1995)
        #expect(r.expires.map { cal.component(.year, from: $0) } == 2030)
        #expect(WhoisClient.referral(in: text) == "whois.example-registrar.com")
        #expect(WhoisClient.referral(in: "refer:        whois.nic.at\n") == "whois.nic.at")
        #expect(WhoisClient.referral(in: "nothing here") == nil)
    }

    @Test func rdapJSON() throws {
        let json = """
        {"objectClassName":"domain","ldhName":"EXAMPLE.COM","status":["active"],
         "events":[{"eventAction":"registration","eventDate":"1995-08-14T04:00:00Z"},{"eventAction":"expiration","eventDate":"2030-08-13T04:00:00.000Z"}],
         "nameservers":[{"ldhName":"A.IANA-SERVERS.NET"}],
         "secureDNS":{"delegationSigned":true},
         "entities":[{"roles":["registrar"],"vcardArray":["vcard",[["version",{},"text","4.0"],["fn",{},"text","RESERVED-IANA"]]],
           "entities":[{"roles":["abuse"],"vcardArray":["vcard",[["email",{},"text","abuse@iana.org"]]]}]}]}
        """
        let r = try #require(WhoisClient.parseRDAP(Data(json.utf8), query: "example.com", kind: .domain))
        #expect(r.registrar == "RESERVED-IANA")
        #expect(r.abuse == "abuse@iana.org")
        #expect(r.nameServers == ["a.iana-servers.net"])
        #expect(r.expires != nil && r.created != nil)
        let signed = r.fields.contains { $0.label == "DNSSEC" && $0.value == "Signed" }
        #expect(signed)
        #expect(WhoisClient.parseRDAP(Data("nope".utf8), query: "x", kind: .domain) == nil)
    }

    @Test func whoisClassification() {
        #expect(WhoisQueryKind.classify("AS13335").0 == .asn)
        #expect(WhoisQueryKind.classify("13335").1 == "13335")
        #expect(WhoisQueryKind.classify("1.1.1.1").0 == .ip)
        #expect(WhoisQueryKind.classify("https://www.Example.com/").1 == "example.com")
    }

    @Test func ports() throws {
        let v6 = try PortList.parse("22, 80,443 8000-8002")
        #expect(v6 == [22, 80, 443, 8000, 8001, 8002])
        let v7 = try PortList.parse("80,80,79-81")
        #expect(v7 == [80, 79, 81])
        expectThrows(NetError.self) { _ = try PortList.parse("0") }
        expectThrows(NetError.self) { _ = try PortList.parse("90-80") }
        expectThrows(NetError.self) { _ = try PortList.parse("abc") }
        expectThrows(NetError.self) { _ = try PortList.parse("") }
        #expect(PortList.top100.count == 100 && Set(PortList.top100).count == 100)
        #expect(Set(PortList.top1000).count == PortList.top1000.count && PortList.top1000.count > 1000)
        #expect(PortList.service(22) == "SSH")
        #expect(TCPProbe.cleanBanner(Data("HTTP/1.1 200 OK\r\nServer: nginx\r\nX: y\r\n\r\n".utf8)) == "HTTP/1.1 200 OK · Server: nginx")
        #expect(TCPProbe.cleanBanner(Data("SSH-2.0-OpenSSH_9.6\r\n".utf8)) == "SSH-2.0-OpenSSH_9.6")
    }

    @Test func portCheckTargets() {
        let t = PortCheckTargets.parse("apple.com:443\nexample.com 25\n[::1]:22\nhttps://x.org\nbare.host")
        #expect(t.map(\.host) == ["apple.com", "example.com", "::1", "x.org", "bare.host"])
        #expect(t.map(\.port) == [443, 25, 22, 443, 443])
    }

    @Test func lanHelpers() {
        #expect(WakeOnLAN.parseMAC("aa:bb:cc:dd:ee:ff") == [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
        #expect(WakeOnLAN.parseMAC("AABB.CCDD.EEFF") != nil)
        #expect(WakeOnLAN.parseMAC("aa:bb:cc") == nil)
        #expect(WakeOnLAN.parseMAC("zz:bb:cc:dd:ee:ff") == nil)
        let pkt = WakeOnLAN.magicPacket(mac: [1, 2, 3, 4, 5, 6])
        let syncOK = pkt.prefix(6).allSatisfy { $0 == 0xFF }
        #expect(pkt.count == 102 && syncOK && Array(pkt[96..<102]) == [1, 2, 3, 4, 5, 6])
        #expect(WakeOnLAN.formatMAC([0xA, 0xB, 0xC, 0xD, 0xE, 0xF]) == "0A:0B:0C:0D:0E:0F")

        var reply = [UInt8](repeating: 0, count: 57)
        reply[56] = 2
        reply += Array("DESKTOP-1      ".utf8) + [0x00, 0x04, 0x00]
        reply += Array("WORKGROUP      ".utf8) + [0x00, 0x84, 0x00]
        #expect(NetBIOS.parseStatus(reply) == "DESKTOP-1")
        #expect(NetBIOS.statusQuery.count == 50)

        let r = SSDP.parseResponse("HTTP/1.1 200 OK\r\nSERVER: Linux UPnP/1.0 Sonos/70.3\r\nLOCATION: http://192.168.1.30:1400/xml/device_description.xml\r\nST: upnp:rootdevice\r\n\r\n")
        #expect(r.location == "http://192.168.1.30:1400/xml/device_description.xml")
        #expect(SSDP.friendlyName(fromXML: "<root><device><friendlyName>Living Room &amp; Kitchen</friendlyName></device></root>") == "Living Room & Kitchen")

        var d = LANDevice(ip: "192.168.1.9"); d.services = ["_ipp._tcp"]
        #expect(d.kind == .printer)
        var g = LANDevice(ip: "192.168.1.1"); g.isGateway = true
        #expect(g.kind == .router && g.displayName == "Router")
        var p = LANDevice(ip: "192.168.1.3"); p.openPorts = [62078]
        #expect(p.kind == .phone)
        let marked = LANScanner.markNew([LANDevice(ip: "1.1.1.1"), LANDevice(ip: "1.1.1.2")], known: ["1.1.1.1"])
        #expect(marked.map(\.isNew) == [false, true])
    }

    @Test func cloudflareTrace() {
        let t = CloudflareTrace.parse("fl=1\nip=203.0.113.5\ncolo=VIE\nloc=AT\nwarp=off\n")
        #expect(t["ip"] == "203.0.113.5" && t["colo"] == "VIE")
        #expect(CloudflareTrace.cityName(colo: "VIE") == "Vienna (VIE)")
        #expect(CloudflareTrace.cityName(colo: "XYZ") == "XYZ")
        #expect(CloudflareTrace.serverDuration("cfRequestDuration;dur=12.5") == 12.5)
        #expect(CloudflareTrace.serverDuration("cache;desc=hit") == nil)
    }

    @Test func mlabLocate() {
        let j = """
        {"results":[{"machine":"mlab1-vie01.mlab-oti.measurement-lab.org","location":{"city":"Vienna","country":"AT"},
          "urls":{"wss:///ndt/v7/download":"wss://ndt-mlab1-vie01.example/ndt/v7/download?token=a","wss:///ndt/v7/upload":"wss://ndt-mlab1-vie01.example/ndt/v7/upload?token=b"}}]}
        """
        let r = MLabSpeedBackend.parseLocate(Data(j.utf8))
        #expect(r?.3 == "Vienna, AT")
        #expect(r?.0.absoluteString.contains("download") == true)
        #expect(MLabSpeedBackend.parseLocate(Data("{}".utf8)) == nil)
    }
}

@Suite struct SpeedMathTests {
    @Test func meterIgnoresWarmup() {
        let m = ThroughputMeter(clock: { 0 })
        // 1 MB in the first second (slow start), then 10 MB/s for 4 s.
        m.seed([(0, 0), (1, 1_000_000), (2, 11_000_000), (3, 21_000_000), (4, 31_000_000), (5, 41_000_000)])
        let bps = m.result(warmup: 1)
        #expect(bps == 80_000_000)
        #expect(m.bytes == 41_000_000)
    }

    @Test func readinessThresholds() {
        let good = Readiness.evaluate(.init(downloadBps: 200e6, uploadBps: 30e6, latency: 12, jitter: 2, loss: 0, loadedLatency: 40))
        let allGood = good.allSatisfy { $0.verdict == .pass }
        #expect(allGood)
        let bad = Readiness.evaluate(.init(downloadBps: 2e6, uploadBps: 0.5e6, latency: 180, jitter: 40, loss: 0.04, loadedLatency: 600))
        #expect(bad.first { $0.use == "Online gaming" }?.verdict == .fail)
        #expect(bad.first { $0.use == "Video calls" }?.verdict == .fail)
        let mid = Readiness.evaluate(.init(downloadBps: 25e6, uploadBps: 10e6, latency: 30, jitter: 5, loss: 0, loadedLatency: 60))
        #expect(mid.first { $0.use == "4K streaming" }?.verdict == .borderline)
        let allUnknown = Readiness.evaluate(.init()).allSatisfy { $0.verdict == .unknown }
        #expect(allUnknown)
    }

    @Test func reliabilityAndCSV() {
        func r(_ d: Double) -> SpeedTestResult { var x = SpeedTestResult(); x.downloadBps = d; return x }
        #expect(SpeedHistory.reliability([r(100), r(100)]) == nil)
        #expect(SpeedHistory.reliability([r(100), r(100), r(100)]) == 100)
        // mean 100, sd = sqrt(((50)^2 + 0 + 50^2)/3) = 40.82 → 59.2
        let v = SpeedHistory.reliability([r(50), r(100), r(150)]) ?? 0
        #expect(abs(v - 59.18) < 0.05)
        var x = r(123_450_000); x.server = "Cloudflare, Vienna"
        let csv = SpeedHistory.csv([x])
        #expect(csv.split(separator: "\n").count == 2 && csv.contains("\"Cloudflare, Vienna\"") && csv.contains("123.45"))
    }

    @Test func bufferbloatGrade() {
        var r = SpeedTestResult()
        r.latency = LatencyStats(samples: [10, 10, 10])
        r.loadedLatencyDown = 45; r.loadedLatencyUp = 20
        #expect(r.bufferbloat == 35 && r.bufferbloatGrade == "B")
        r.loadedLatencyDown = 12
        #expect(r.bufferbloatGrade == "A")
    }
}

@Suite struct WebAndCertTests {
    static let der = Array(Data(base64Encoded: "MIICKDCCAc6gAwIBAgIUWADrO/rigg78FDYnaDfvZ1CL+UQwCgYIKoZIzj0EAwIwRzEeMBwGA1UEAwwVdGVzdC5uZXh1dGlsaXR5LmxvY2FsMRgwFgYDVQQKDA9OZXhVdGlsaXR5IFRlc3QxCzAJBgNVBAYTAkFUMB4XDTI2MTIxMDE4MjUwOVoXDTI3MTIxMDE4MjUwOVowRzEeMBwGA1UEAwwVdGVzdC5uZXh1dGlsaXR5LmxvY2FsMRgwFgYDVQQKDA9OZXhVdGlsaXR5IFRlc3QxCzAJBgNVBAYTAkFUMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEOu6GXtCMfzKrSewfp0gGtFJutOcEwLiimub/iIYqaf7C/4j/euBgpqTyUFFc7nVIbDy66c7wVjj11tQSU2A4AqOBlzCBlDAdBgNVHQ4EFgQUc9UHaPH3aMOFkJ/SS31YbuEeENAwHwYDVR0jBBgwFoAUc9UHaPH3aMOFkJ/SS31YbuEeENAwDwYDVR0TAQH/BAUwAwEB/zBBBgNVHREEOjA4ghV0ZXN0Lm5leHV0aWxpdHkubG9jYWyCGXd3dy50ZXN0Lm5leHV0aWxpdHkubG9jYWyHBMCoAQUwCgYIKoZIzj0EAwIDSAAwRQIhAOf9RuwMwp0wvHIWdUJWxynIzjOj9xGGoc2GR9V4dWnPAiBX8JIie5MGJbQm5zOw/95ojMaN36TtQxQgnUhdMumz2g==")!)

    @Test func x509() throws {
        let c = try #require(X509.parse(Self.der))
        #expect(c.subject.contains("CN=test.nexutility.local"))
        #expect(c.subject.contains("O=NexUtility Test"))
        #expect(c.issuer == c.subject) // self-signed
        #expect(c.altNames.contains("www.test.nexutility.local") && c.altNames.contains("192.168.1.5"))
        #expect(c.publicKey == "EC P-256")
        #expect(c.signatureAlgorithm == "ECDSA with SHA-256")
        let cal = Calendar(identifier: .gregorian)
        #expect(c.notAfter.flatMap { cal.dateComponents(in: TimeZone(identifier: "UTC")!, from: $0).year } == 2027)
        #expect(X509.parse([0x30, 0x03, 0x02, 0x01, 0x01]) == nil)
        #expect(X509.parse([]) == nil)
    }

    @Test func securityGrade() {
        let all = WebsiteTester.securityHeaderChecks(headers: [("strict-transport-security", "max-age=1"), ("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'"),
                                                               ("X-Content-Type-Options", "nosniff"), ("Referrer-Policy", "no-referrer"), ("Permissions-Policy", "camera=()")], https: true)
        let allPresent = all.allSatisfy { $0.present }
        #expect(allPresent)
        #expect(WebsiteTester.grade(all, https: true) == "A+")
        let none = WebsiteTester.securityHeaderChecks(headers: [], https: true)
        #expect(WebsiteTester.grade(none, https: true) == "F")
        #expect(WebsiteTester.grade(all, https: false) == "D")
        #expect(WebsiteTester.normalize("example.com")?.absoluteString == "https://example.com")
        #expect(WebsiteTester.normalize("http://x.org/a")?.scheme == "http")
        #expect(WebsiteTester.normalize("  ") == nil)
    }
}
