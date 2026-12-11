import Foundation
import Testing
@testable import NexDev

@Suite struct QRContentTests {
    @Test func testWiFiEscapesSpecialCharacters() {
        var c = QRContent(type: .wifi)
        c.ssid = "Cafe;Guest"
        c.password = "p:a\\ss,\"x"
        #expect(c.payload == "WIFI:T:WPA;S:Cafe\\;Guest;P:p\\:a\\\\ss\\,\\\"x;;")
        c.security = .none
        c.hidden = true
        #expect(c.payload == "WIFI:T:nopass;S:Cafe\\;Guest;H:true;;")
    }

    @Test func testURLGetsScheme() {
        var c = QRContent(type: .url)
        c.text = "example.com/menu"
        #expect(c.payload == "https://example.com/menu")
        c.text = "http://a.b"
        #expect(c.payload == "http://a.b")
    }

    @Test func testVCard() {
        var c = QRContent(type: .contact)
        c.firstName = "Ana"; c.lastName = "Gruber"; c.organization = "Nex, GmbH"; c.email = "ana@example.org"
        let v = c.payload
        #expect(v.hasPrefix("BEGIN:VCARD\nVERSION:3.0\nN:Gruber;Ana;;;\nFN:Ana Gruber\n"))
        #expect(v.contains("ORG:Nex\\, GmbH"))
        #expect(v.contains("EMAIL;TYPE=INTERNET:ana@example.org"))
        #expect(v.hasSuffix("END:VCARD"))
    }

    @Test func testEmailSMSPhone() {
        var c = QRContent(type: .email)
        c.email = "a@b.c"; c.subject = "Hi there"; c.body = "x&y"
        #expect(c.payload == "mailto:a@b.c?subject=Hi%20there&body=x%26y")
        c.type = .sms; c.phone = "+43 660 123"; c.body = "Hello"
        #expect(c.payload == "SMSTO:+43660123:Hello")
        c.type = .phone
        #expect(c.payload == "tel:+43660123")
    }

    @Test func testLocationAndSocial() {
        var c = QRContent(type: .location)
        c.latitude = "48.2082"; c.longitude = "16.3738"
        #expect(c.payload == "https://maps.apple.com/?ll=48.2082,16.3738")
        c.useAppleMaps = false
        #expect(c.payload == "geo:48.2082,16.3738")
        c.type = .social; c.platform = .instagram; c.text = "@nex"
        #expect(c.payload == "https://www.instagram.com/nex")
        c.platform = .mastodon; c.text = "nex@fosstodon.org"
        #expect(c.payload == "https://fosstodon.org/@nex")
        c.platform = .whatsapp; c.text = "+43 660 1234"
        #expect(c.payload == "https://wa.me/436601234")
    }

    @Test func testEventUsesUTC() {
        var c = QRContent(type: .event)
        c.eventTitle = "Launch"
        c.eventStart = Date(timeIntervalSince1970: 1_800_000_000)
        c.eventEnd = Date(timeIntervalSince1970: 1_800_003_600)
        #expect(c.payload.contains("DTSTART:20270115T080000Z"))
        #expect(c.payload.contains("DTEND:20270115T090000Z"))
    }

    @Test func testMissingFields() {
        #expect(QRContent(type: .wifi).missing != nil)
        var c = QRContent(type: .location)
        c.latitude = "x"; c.longitude = "1"
        #expect(c.missing != nil)
    }
}

@Suite struct CodeMatrixTests {
    @Test func testQRVersion1HasFindersInTheRightCorners() throws {
        let m = try CodeGenerator.matrix(for: "A", symbology: .qr, correction: .L)
        #expect(m.width == 21)
        #expect(m.height == 21)
        #expect(m.qrVersion == 1)
        #expect(m.hasFinder(x: 0, y: 0))
        #expect(m.hasFinder(x: 14, y: 0))
        #expect(m.hasFinder(x: 0, y: 14))
        #expect(!(m.hasFinder(x: 14, y: 14)))
        // Timing pattern alternates on row 6 between the finders.
        #expect((8...12).map { m[$0, 6] } == [true, false, true, false, true])
    }

    @Test func testHigherCorrectionMakesBiggerCode() throws {
        let text = String(repeating: "https://example.com/", count: 4)
        let low = try CodeGenerator.matrix(for: text, symbology: .qr, correction: .L)
        let high = try CodeGenerator.matrix(for: text, symbology: .qr, correction: .H)
        #expect(high.width > low.width)
    }

    @Test func aztec() throws {
        let aztec = try CodeGenerator.matrix(for: "Hello", symbology: .aztec)
        #expect(aztec.width == aztec.height)
        #expect(aztec.width >= 15)
    }

    @Test func pdf417AndCode128() throws {
        let pdf = try CodeGenerator.matrix(for: "Hello", symbology: .pdf417)
        #expect(pdf.width > pdf.height)
        let c128 = try CodeGenerator.matrix(for: "ABC-123", symbology: .code128)
        #expect(c128.height == 1)
        #expect(c128[0, 0])
        #expect(throws: (any Error).self) { try CodeGenerator.matrix(for: "Grüße", symbology: .code128) }
        #expect(throws: (any Error).self) { try CodeGenerator.matrix(for: "", symbology: .qr) }
    }

    @Test func testEAN13() throws {
        #expect(EAN13.checkDigit([4, 0, 0, 6, 3, 8, 1, 3, 3, 3, 9, 3]) == 1)
        #expect(EAN13.digits("400638133393") == "4006381333931")
        #expect(throws: Never.self) { try EAN13.normalize("4006381333931") }
        #expect(throws: (any Error).self) { try EAN13.normalize("4006381333932") }
        #expect(throws: (any Error).self) { try EAN13.normalize("12ab") }
        let bits = try EAN13.bits("4006381333931")
        #expect(bits.count == 95)
        #expect(bits.hasPrefix("101"))
        #expect(bits.hasSuffix("101"))
        #expect(String(bits.dropFirst(45).prefix(5)) == "01010")
        // UPC-A 036000291452 as EAN-13 with a leading zero.
        #expect(throws: Never.self) { try EAN13.normalize("0036000291452") }
    }

    @Test func testGeometryAndSVG() throws {
        let m = try CodeGenerator.matrix(for: "NexUtility", symbology: .qr)
        var style = CodeStyle()
        style.moduleShape = .dots
        style.eyeFrame = .leaf
        style.caption = "Scan <me>"
        let g = CodeGeometry(matrix: m, style: style)
        #expect(!(g.dataPath.isEmpty))
        #expect(!(g.eyeFramePath.isEmpty))
        #expect(!(g.eyeBallPath.isEmpty))
        let svg = CodeLayout(geometry: g).svg(logoPNG: nil)
        #expect(svg.hasPrefix("<svg xmlns=\"http://www.w3.org/2000/svg\""))
        #expect(svg.contains("fill-rule=\"evenodd\""))
        #expect(svg.contains("Scan &lt;me&gt;"))
        #expect(svg.hasSuffix("</svg>\n"))
        // Every shape draws for every module style.
        for shape in ModuleShape.allCases {
            style.moduleShape = shape
            #expect(!(CodeGeometry(matrix: m, style: style).dataPath.isEmpty), "\(shape.rawValue)")
        }
    }

    @Test func testLogoForcesHighCorrectionAndCentres() throws {
        var style = CodeStyle()
        style.logoPNG = Data([0x89])
        #expect(style.effectiveCorrection == .H)
        let m = try CodeGenerator.matrix(for: "https://example.com", symbology: .qr, correction: .H)
        let r = try #require(CodeGeometry(matrix: m, style: style).logoRect)
        #expect(abs(r.midX - (Double(m.width) / 2)) <= 0.001)
        #expect(abs(r.midY - (Double(m.height) / 2)) <= 0.001)
    }

    @Test func testLibrarySearch() {
        var c = QRContent(type: .wifi)
        c.ssid = "Office"
        let d = QRDocument(name: "Guest", content: c, style: CodeStyle())
        #expect(d.matches("office"))
        #expect(d.matches("wi-fi"))
        #expect(!(d.matches("printer")))
    }
}
