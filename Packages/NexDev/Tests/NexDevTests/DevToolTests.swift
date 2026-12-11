import Foundation
import Testing
@testable import NexDev

@Suite struct JSONTests {
    @Test func roundTripKeepsOrderAndNumbers() throws {
        let src = #"{"b":1,"a":[true,null,12345678901234567890,0.1,-2.5e10],"s":"é\n\"q\""}"#
        let v = try JSONParser.parse(src).value
        #expect(JSONWriter.write(v, indent: .minified) == src)
    }

    @Test func pretty() throws {
        let v = try JSONParser.parse(#"{"a":[1,2],"b":{}}"#).value
        #expect(JSONWriter.write(v, indent: .two) == "{\n  \"a\": [\n    1,\n    2\n  ],\n  \"b\": {}\n}")
    }

    @Test func errorPosition() {
        do {
            _ = try JSONParser.parse("{\n  \"a\": 1,\n  \"b\" 2\n}", lenient: false)
            Issue.record("should fail")
        } catch let e as JSONParseError {
            #expect(e.line == 3)
            #expect(e.column == 7)
        } catch { Issue.record("wrong error \(error)") }
    }

    @Test func strictRejectsJSON5() {
        #expect(throws: JSONParseError.self) { try JSONParser.parse("{a: 1,}", lenient: false) }
        #expect(throws: JSONParseError.self) { try JSONParser.parse("[01]", lenient: false) }
        #expect(throws: JSONParseError.self) { try JSONParser.parse("[1] x", lenient: false) }
        #expect(throws: JSONParseError.self) { try JSONParser.parse("", lenient: false) }
    }

    @Test func json5() throws {
        let r = try JSONParser.parse("// c\n{a: 'x', /* c */ b: [1, 2,], c: 0x1F, d: .5,}")
        #expect(r.usedExtensions)
        #expect(JSONWriter.write(r.value, indent: .minified) == #"{"a":"x","b":[1,2],"c":31,"d":0.5}"#)
    }

    @Test func duplicatesAndSurrogates() throws {
        let r = try JSONParser.parse(#"{"a":1,"a":2,"e":"😀"}"#)
        #expect(r.duplicateKeys == ["a (line 1)"])
        #expect(r.value["e"] == .string("😀"))
    }

    @Test func deepNestingIsAnErrorNotACrash() {
        let deep = String(repeating: "[", count: 5000) + String(repeating: "]", count: 5000)
        #expect(throws: JSONParseError.self) { try JSONParser.parse(deep) }
    }

    @Test func sortKeys() throws {
        let v = try JSONParser.parse(#"{"b":{"y":1,"x":2},"a":0,"a10":1,"a2":1}"#).value.sortedKeys()
        #expect(JSONWriter.write(v, indent: .minified) == #"{"a":0,"a2":1,"a10":1,"b":{"x":2,"y":1}}"#)
    }

    @Test func yamlRoundTrip() throws {
        let v = try JSONParser.parse(#"{"name":"Nex","n":3,"ok":true,"empty":"","list":[1,{"a":"yes"}],"nested":{"k":null}}"#).value
        let yaml = JSONConvert.toYAML(v)
        #expect(yaml.contains("name: Nex"))
        #expect(yaml.contains("empty: \"\""))
        #expect(yaml.contains("a: \"yes\""))
        let back = try JSONConvert.parse(yaml, from: .yaml)
        #expect(back == v)
    }

    @Test func csvRoundTrip() throws {
        let v = try JSONParser.parse(#"[{"id":1,"name":"A, B","zip":"0123","tags":[1]},{"id":2,"name":"C \"q\""}]"#).value
        let csv = try JSONConvert.toCSV(v)
        #expect(csv == "id,name,zip,tags\n1,\"A, B\",0123,[1]\n2,\"C \"\"q\"\"\",,")
        let back = try JSONConvert.fromCSV("id;name\n1;x\n2;\"y;z\"\n")
        #expect(JSONWriter.write(back, indent: .minified) == #"[{"id":1,"name":"x"},{"id":2,"name":"y;z"}]"#)
    }

    @Test func xmlRoundTrip() throws {
        let xml = #"<root id="7"><item>a</item><item>b</item><name>N &amp; M</name></root>"#
        let v = try JSONConvert.parse(xml, from: .xml)
        #expect(JSONWriter.write(v, indent: .minified) == #"{"root":{"@id":7,"item":["a","b"],"name":"N & M"}}"#)
        let out = JSONConvert.toXML(v["root"]!, root: "root")
        #expect(out.contains("<root id=\"7\">"))
        #expect(out.contains("<name>N &amp; M</name>"))
    }

    @Test func plistRoundTrip() throws {
        let v = try JSONParser.parse(#"{"a":1,"b":"x","c":[true,2.5]}"#).value
        let plist = try JSONConvert.toPlist(v)
        #expect(try JSONConvert.parse(plist, from: .plist) == v)
    }

    @Test func detection() {
        #expect(JSONConvert.detect(" {\"a\":1}") == .json)
        #expect(JSONConvert.detect("<?xml version=\"1.0\"?><a/>") == .xml)
        #expect(JSONConvert.detect("name: x\nb: 2") == .yaml)
        #expect(JSONConvert.detect("a,b\n1,2") == .csv)
    }

    @Test func jsonPath() throws {
        let v = try JSONParser.parse(JSONTool.sample).value
        #expect(try JSONPath.query("$.name", in: v).first?.value == .string("NexUtility"))
        #expect(try JSONPath.query("$.tags[*]", in: v).count == 3)
        #expect(try JSONPath.query("$.tags[-1]", in: v).first?.value == .string("ipad"))
        #expect(try JSONPath.query("$.tags[0:2]", in: v).count == 2)
        #expect(try JSONPath.query("$..id", in: v).map(\.path) == ["$.releases[0].id", "$.releases[1].id"])
        #expect(try JSONPath.query("$.releases[?(@.id > 1)].date", in: v).first?.value == .string("2026-12-11"))
        #expect(try JSONPath.query("$.releases[?(@.notes)]", in: v).count == 1)
        #expect(try JSONPath.query("$.owner['city']", in: v).first?.value == .string("Vienna"))
        #expect(throws: CodecError.self) { try JSONPath.query("$.tags[", in: v) }
    }

    @Test func structuralDiff() throws {
        let a = try JSONParser.parse(#"{"a":1,"b":[1,2],"c":"x"}"#).value
        let b = try JSONParser.parse(#"{"c":"x","b":[1,3,4],"d":true}"#).value
        let changes = JSONDiff.compare(a, b)
        #expect(changes.contains(JSONChange(kind: .removed, path: "$.a", old: "1", new: nil)))
        #expect(changes.contains(JSONChange(kind: .changed, path: "$.b[1]", old: "2", new: "3")))
        #expect(changes.contains(JSONChange(kind: .added, path: "$.b[2]", old: nil, new: "4")))
        #expect(changes.contains(JSONChange(kind: .added, path: "$.d", old: nil, new: "true")))
        #expect(changes.count == 4)
        #expect(JSONDiff.compare(try JSONParser.parse(#"{"x":1,"y":2}"#).value, try JSONParser.parse(#"{"y":2,"x":1}"#).value).isEmpty)
    }

    @Test func swiftCodable() throws {
        let v = try JSONParser.parse(#"{"user_name":"a","age":3,"score":1.5,"tags":["x"],"items":[{"id":1},{"id":2,"note":"n"}],"class":true}"#).value
        let code = SwiftCodableGenerator.generate(v)
        #expect(code.contains("struct Root: Codable, Hashable"))
        #expect(code.contains("let userName: String"))
        #expect(code.contains("case userName = \"user_name\""))
        #expect(code.contains("let age: Int"))
        #expect(code.contains("let score: Double"))
        #expect(code.contains("let tags: [String]"))
        #expect(code.contains("let items: [Item]"))
        #expect(code.contains("let note: String?"))
        #expect(code.contains("let `class`: Bool"))
    }

    @Test func bigFileIsFast() throws {
        var s = "["
        for i in 0..<50_000 { s += (i > 0 ? "," : "") + #"{"id":\#(i),"name":"item \#(i)","v":[1,2,3]}"# }
        s += "]"
        let start = Date()
        let v = try JSONParser.parse(s).value
        _ = JSONWriter.write(v)
        #expect(Date().timeIntervalSince(start) < 10)
    }
}

@Suite struct RegexTests {
    @Test func icuMatchesAndGroups() async throws {
        let r = try await RegexEngine.run(pattern: "(?<y>\\d{4})-(\\d{2})", text: "a 2026-12 b 2027-01", flavor: .icu,
                                          flags: RegexFlags(), replacement: "$2/$1")
        #expect(r.matches.count == 2)
        #expect(r.matches[0].groupNames.first == "y")
        #expect(r.matches[1].range == NSRange(location: 12, length: 7))
        #expect(r.replaced == "a 12/2026 b 01/2027")
    }

    @Test func javascript() async throws {
        let r = try await RegexEngine.run(pattern: "(\\w)(\\d)?", text: "a1 b", flavor: .javascript, flags: RegexFlags(), replacement: "[$1]")
        #expect(r.matches.count == 2)
        #expect(r.matches[1].groups[1] == nil)
        #expect(r.replaced == "[a] [b]")
        #expect(RegexEngine.validate("(", flavor: .javascript, flags: RegexFlags()) != nil)
    }

    @Test func catastrophicBacktrackingStops() async throws {
        let start = Date()
        let r = try await RegexEngine.run(pattern: "(a+)+$", text: String(repeating: "a", count: 40) + "!", flavor: .icu,
                                          flags: RegexFlags(), replacement: nil, timeout: 1)
        #expect(Date().timeIntervalSince(start) < 3)
        #expect(r.timedOut || r.matches.isEmpty)
    }

    @Test func groupNames() {
        #expect(RegexEngine.groupNames(in: "(?<a>x)(y)(?:z)(?<b>w)[(]") == ["a", nil, "b"])
    }

    @Test func explainer() {
        let t = RegexExplainer.explain("^\\d{3}-[a-z]+$")
        #expect(t.map(\.text) == ["^", "\\d{3}", "-", "[a-z]+", "$"])
        #expect(t[1].meaning.contains("exactly 3 times"))
    }

    @Test func libraryPatternsCompileAndMatchSamples() throws {
        for item in RegexLibraryItem.builtIn {
            let re = try NSRegularExpression(pattern: item.pattern, options: [.anchorsMatchLines])
            #expect(re.numberOfMatches(in: item.sample, range: NSRange(item.sample.startIndex..., in: item.sample)) > 0, "\(item.name)")
        }
    }
}

@Suite struct DiffTests {
    @Test func basic() {
        let r = DiffEngine.diff("a\nb\nc\n", "a\nB\nc\nd\n")
        #expect(r.added == 2 && r.removed == 1)
        #expect(r.rows.map(\.kind) == [.same, .changed, .same, .added])
        #expect(DiffEngine.unified(r, leftName: "x", rightName: "y") == "--- x\n+++ y\n@@ -1,3 +1,4 @@\n a\n-b\n+B\n c\n+d\n")
    }

    @Test func ignoreOptions() {
        #expect(DiffEngine.diff("A  b", "a b", options: DiffOptions(ignoreWhitespace: true, ignoreCase: true)).identical)
        #expect(!DiffEngine.diff("A", "a").identical)
    }

    @Test func patchRoundTrip() throws {
        let a = (1...40).map { "line \($0)" }.joined(separator: "\n") + "\n"
        var bl = (1...40).map { "line \($0)" }
        bl[4] = "changed 5"; bl.insert("new", at: 30); bl.remove(at: 38)
        let b = bl.joined(separator: "\n") + "\n"
        let patch = DiffEngine.unified(DiffEngine.diff(a, b))
        #expect(try DiffEngine.applyPatch(patch, to: a) == b)
        #expect(throws: CodecError.self) { try DiffEngine.applyPatch(patch, to: "other\n") }
    }

    @Test func inline() {
        let s = DiffEngine.inline("the quick fox", "the slow fox", wordLevel: true)
        #expect(s.left.filter(\.changed).map(\.text) == ["quick"])
        #expect(s.right.filter(\.changed).map(\.text) == ["slow"])
    }

    @Test func largeFile() {
        let a = (0..<100_000).map { "row \($0)" }.joined(separator: "\n")
        var lines = (0..<100_000).map { "row \($0)" }
        lines[50_000] = "edited"
        let start = Date()
        let r = DiffEngine.diff(a, lines.joined(separator: "\n"))
        #expect(r.added == 1 && r.removed == 1)
        #expect(Date().timeIntervalSince(start) < 10)
    }
}

@Suite struct TimestampTests {
    let utc = TimeZone(identifier: "UTC")!

    @Test func epochUnits() {
        #expect(TimestampConverter.parse("1796896800", zone: utc)?.date == Date(timeIntervalSince1970: 1_796_896_800))
        #expect(TimestampConverter.parse("1796896800123", zone: utc)?.interpretation == "Unix milliseconds")
        #expect(TimestampConverter.parse("1796896800123456", zone: utc)?.interpretation == "Unix microseconds")
        #expect(TimestampConverter.parse("-86400", zone: utc)?.date == Date(timeIntervalSince1970: -86400))
        #expect(TimestampConverter.parse("25569", unit: .excel, zone: utc)?.date == Date(timeIntervalSince1970: 0))
        #expect(TimestampConverter.parse("0", unit: .apple, zone: utc)?.date == Date(timeIntervalSinceReferenceDate: 0))
    }

    @Test func formats() {
        let d = Date(timeIntervalSince1970: 1_796_896_800)
        #expect(TimestampConverter.parse("2026-12-10T10:00:00Z", zone: utc)?.date == d)
        #expect(TimestampConverter.parse("2026-12-10T11:00:00.000+01:00", zone: utc)?.date == d)
        #expect(TimestampConverter.parse("Thu, 10 Dec 2026 10:00:00 +0000", zone: utc)?.date == d)
        #expect(TimestampConverter.parse("10.12.2026 11:00", zone: TimeZone(identifier: "Europe/Vienna")!)?.date == d)
        #expect(TimestampConverter.parse("not a date", zone: utc) == nil)
    }

    @Test func rows() {
        let rows = TimestampConverter.rows(for: Date(timeIntervalSince1970: 1_796_896_800), zone: utc)
        func v(_ l: String) -> String? { rows.first { $0.label == l }?.value }
        #expect(v("Unix milliseconds") == "1796896800000")
        #expect(v("ISO 8601 (UTC)") == "2026-12-10T10:00:00Z")
        #expect(v("ISO week") == "W50 of 2026")
        #expect(v("Day of year") == "344")
    }

    @Test func dstVienna() {
        let vienna = TimeZone(identifier: "Europe/Vienna")!
        let summer = TimestampConverter.rows(for: Date(timeIntervalSince1970: 1_782_000_000), zone: vienna)
        #expect(summer.first { $0.label == "UTC offset" }?.value.hasPrefix("UTC+02:00") == true)
        let winter = TimestampConverter.rows(for: Date(timeIntervalSince1970: 1_796_896_800), zone: vienna)
        #expect(winter.first { $0.label == "UTC offset" }?.value == "UTC+01:00")
    }
}

@Suite struct IdentifierTests {
    @Test func uuid7SortsAndValidates() throws {
        var o = GeneratorOptions(); o.kind = .uuid7; o.count = 1000
        let ids = try IdentifierGenerator.generate(o)
        #expect(ids == ids.sorted())
        #expect(Set(ids).count == 1000)
        let i = IdentifierGenerator.inspect(ids[0])
        #expect(i?.version == "7")
        #expect(i?.variant == "RFC 9562 / 4122")
        #expect(abs(i!.timestamp!.timeIntervalSinceNow) < 5)
    }

    @Test func uuid4Format() throws {
        var o = GeneratorOptions(); o.count = 3; o.uppercase = true; o.hyphens = false
        for id in try IdentifierGenerator.generate(o) {
            #expect(id.count == 32 && id == id.uppercased())
            #expect(IdentifierGenerator.inspect(id)?.version == "4")
        }
    }

    @Test func ulid() throws {
        let now = Date(timeIntervalSince1970: 1_469_918_176.385)
        #expect(IdentifierGenerator.ulid(ms: 1_469_918_176_385, random: [UInt8](repeating: 0, count: 10)) == "01ARYZ6S410000000000000000")
        let ids = IdentifierGenerator.ulids(count: 50, now: now)
        #expect(ids == ids.sorted() && Set(ids).count == 50 && ids.allSatisfy { $0.count == 26 })
        #expect(abs(IdentifierGenerator.inspect(ids[0])!.timestamp!.timeIntervalSince1970 - 1_469_918_176.385) < 0.002)
    }

    @Test func randomNumbersUnique() throws {
        var o = GeneratorOptions(); o.kind = .randomNumber; o.minValue = 1; o.maxValue = 10; o.count = 10; o.unique = true
        #expect(Set(try IdentifierGenerator.generate(o)).count == 10)
        o.count = 11
        #expect(throws: CodecError.self) { try IdentifierGenerator.generate(o) }
    }

    @Test func noDuplicatesInLargeRun() throws {
        var o = GeneratorOptions(); o.kind = .nanoid; o.count = 10_000
        #expect(Set(try IdentifierGenerator.generate(o)).count == 10_000)
    }

    @Test func v1Timestamp() {
        // RFC 9562 test vector for v1: 2022-02-22 19:22:22 UTC.
        let i = IdentifierGenerator.inspect("C232AB00-9414-11EC-B3C8-9F6BDECED846")
        #expect(i?.version == "1")
        #expect(abs((i?.timestamp?.timeIntervalSince1970 ?? 0) - 1_645_557_742) < 1)
    }
}

@Suite struct JWTTests {
    static let hsToken = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"

    @Test func decodeAndHS256() throws {
        let j = try JWTDecoder.decode("Bearer " + Self.hsToken)
        #expect(j.algorithm == "HS256")
        #expect(j.payload["name"] == .string("John Doe"))
        #expect(j.claims.first { $0.key == "iat" }?.date == Date(timeIntervalSince1970: 1_516_239_022))
        #expect(JWTDecoder.verify(j, key: "your-256-bit-secret") == .valid)
        #expect(JWTDecoder.verify(j, key: "wrong") == .invalid)
        #expect(j.timeStatus() == .noExpiry)
    }

    @Test func rs256() throws {
        let j = try JWTDecoder.decode("eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJuZXgiLCJpYXQiOjE3OTY4OTY4MDB9.XG75etDb2r83QK8VJUwqQpAN7iFuzRnPgjNPA8vnxRzQjG05HIs9_tJt43w9RJw_rMah5K3tTc1Nvlr-q6JYdt8LJnTN_WUTuTZCHXh5zlpgTZaaMa_6hgBfWvuBtagEWtNuyVTGB20YpkYJC8Gqy_csRFLkFmXtJRNZdGrITCyQcuEDvdylI2f73bPjOegOWtc4eHUYDOVi-IhZRp5O9YuRBylP1S02t-ytrcIwN1DX-w9Tx8nFqseK2_3syGSlDCb-sreJV2vIuBfdTjJM2Hi676EN42LcBrEMx626n3yMLqYwDxnycKLGZBEvLl4-mpWK7F_jZajJez5qlGLofQ")
        #expect(JWTDecoder.verify(j, key: "-----BEGIN PUBLIC KEY-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEArjFgGkH6vIFhYVowr+kw\nxqH5wA84U8UglRqA8zMd1IbUrxsslT2UNppo8RPcUl0fWtt/TuI5031SLaXy3G1V\nVS1KPj/BjR+exR4s1IokSMWgsXUJ9fCUy68yndRQgaUuftYdLaswyReebpqokKpV\nzE0oCoRsrUb+lrPKSlS1EnqRKjRbO3/clBCp5KpWZv6R+SM4IHS+EixCFRg1n/IV\n0rIZR0s4cL+X36Nt/o3q5JTFx0Gml3o3FZrGgRq24UawZ3C/MvDaixyVJaN/pk3Q\nQeXHPEVhF6WiFz6clx9odR8mnaWmzPPPqMSJeFyvVvW1afLXG5YRfrsfCla086dm\nsQIDAQAB\n-----END PUBLIC KEY-----\n") == .valid)
    }

    @Test func es256() throws {
        let j = try JWTDecoder.decode("eyJhbGciOiJFUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJuZXgiLCJpYXQiOjE3OTY4OTY4MDB9.6nyy9SyTxFrIvmPF6hEveYuiyJUFHdpR8zF3Swe5nZgIFWoQ4WcVWp3XtEZ1ptRtpZ_gScyWgWSri2usi0X86w")
        #expect(JWTDecoder.verify(j, key: "-----BEGIN PUBLIC KEY-----\nMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEBTL9DH7GObI7Io8GK4VBCONvr+yM\npZjzmir9eNU4R2sL/KhTg9w8tehNFyzqAJSO913Y+CMNg9iTB+Jj7O6NzQ==\n-----END PUBLIC KEY-----\n") == .valid)
    }

    @Test func malformed() {
        #expect(throws: CodecError.self) { try JWTDecoder.decode("abc.def") }
        #expect(throws: CodecError.self) { try JWTDecoder.decode("a.b.c.d.e") }
    }
}

@Suite struct BaseTests {
    @Test func conversions() throws {
        let v = try BaseConverter.parse("255", base: 10, width: .w8)
        #expect(BaseConverter.string(v, base: 16, width: .w8, signed: false) == "FF")
        #expect(BaseConverter.string(v, base: 2, width: .w8, signed: false) == "11111111")
        #expect(BaseConverter.string(v, base: 10, width: .w8, signed: true) == "-1")
        #expect(try BaseConverter.parse("-1", base: 10, width: .w16) == 0xFFFF)
        #expect(try BaseConverter.parse("0x7f", base: 10, width: .w8) == 127)
        #expect(try BaseConverter.parse("zz", base: 36, width: .w16) == 1295)
        #expect(try BaseConverter.parse("18446744073709551615", base: 10, width: .w64) == .max)
        #expect(try BaseConverter.parse("-9223372036854775808", base: 10, width: .w64) == 0x8000_0000_0000_0000)
        #expect(throws: CodecError.self) { try BaseConverter.parse("256", base: 10, width: .w8) }
        #expect(throws: CodecError.self) { try BaseConverter.parse("12", base: 2, width: .w8) }
        #expect(BaseConverter.string(0, base: 16, width: .w32, signed: false, grouped: true) == "0000 0000")
    }

    @Test func ieee754() {
        let p = BaseConverter.float64(0.1)
        #expect(p.hex == "3FB999999999999A")
        #expect(p.unbiasedExponent == -4)
        #expect(BaseConverter.float32(1).hex == "3F800000")
        #expect(BaseConverter.float64(-0.0).kind == "Negative zero")
    }
}

@Suite struct CronTests {
    @Test func parsing() throws {
        let c = try CronExpression("*/15 9-17 * * MON-FRI")
        #expect(c.minutes == [0, 15, 30, 45])
        #expect(c.hours.count == 9)
        #expect(c.weekdays == [1, 2, 3, 4, 5])
        #expect(throws: CodecError.self) { try CronExpression("60 * * * *") }
        #expect(throws: CodecError.self) { try CronExpression("* * *") }
    }

    @Test func nextRuns() throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let from = Date(timeIntervalSince1970: 1_796_896_800) // Thu 2026-12-10 10:00 UTC
        let runs = try CronExpression("30 7 * * 1-5").nextRuns(after: from, count: 3, calendar: cal)
        let f = ISO8601DateFormatter()
        #expect(runs.map { f.string(from: $0) } == ["2026-12-11T07:30:00Z", "2026-12-14T07:30:00Z", "2026-12-15T07:30:00Z"])
        let feb = try CronExpression("0 0 29 2 *").nextRuns(after: from, count: 1, calendar: cal)
        #expect(feb.map { f.string(from: $0) } == ["2028-02-29T00:00:00Z"])
    }

    @Test func explanation() throws {
        #expect(try CronExpression("30 7 * * 1-5").explanation == "At 07:30, on Monday to Friday.")
        #expect(try CronExpression("*/5 * * * *").explanation == "Every 5 minutes.")
        #expect(try CronExpression("@monthly").explanation == "At 00:00, on day 1 of the month.")
    }

    @Test func chmod() {
        #expect(FileMode(octal: "755")?.symbolic == "rwxr-xr-x")
        #expect(FileMode(symbolic: "-rw-r--r--")?.octal == "644")
        #expect(FileMode(octal: "4755")?.symbolic == "rwsr-xr-x")
        #expect(FileMode(symbolic: "rwxrwxrwt")?.octal == "1777")
        #expect(FileMode(octal: "9") == nil)
    }
}

@Suite struct URLTests {
    @Test func parseAndRebuild() {
        let p = URLParts("https://user:pw@example.org:8443/a%20b/c?x=1&y=%C3%A4&z#frag")
        #expect(p?.scheme == "https")
        #expect(p?.host == "example.org")
        #expect(p?.user == "user" && p?.password == "pw")
        #expect(p?.port == "8443")
        #expect(p?.path == "/a b/c")
        #expect(p?.query.map(\.name) == ["x", "y", "z"])
        #expect(p?.query[1].value == "ä")
        #expect(p?.query[2].value == nil)
        #expect(p?.fragment == "frag")
        let q = URLParts("https://example.com/a%20b?q=%C3%A4#f")!
        #expect(q.string == "https://example.com/a%20b?q=%C3%A4#f")
    }
}
