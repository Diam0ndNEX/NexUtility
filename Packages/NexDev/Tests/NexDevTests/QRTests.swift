import XCTest
@testable import NexDev

final class QRContentTests: XCTestCase {
    func testWiFiEscapesSpecialCharacters() {
        var c = QRContent(type: .wifi)
        c.ssid = "Cafe;Guest"
        c.password = "p:a\\ss,\"x"
        XCTAssertEqual(c.payload, "WIFI:T:WPA;S:Cafe\;Guest;P:p\\:a\\\\ss\\,\\\"x;;")
        c.security = .none
        c.hidden = true
        XCTAssertEqual(c.payload, "WIFI:T:nopass;S:Cafe\;Guest;H:true;;")
    }

    func testURLGetsScheme() {
        var c = QRContent(type: .url)
        c.text = "example.com/menu"
        XCTAssertEqual(c.payload, "https://example.com/menu")
        c.text = "http://a.b"
        XCTAssertEqual(c.payload, "http://a.b")
    }

    func testVCard() {
        var c = QRContent(type: .contact)
        c.firstName = "Ana"; c.lastName = "Gruber"; c.organization = "Nex, GmbH"; c.email = "ana@example.org"
        let v = c.payload
        XCTAssertTrue(v.hasPrefix("BEGIN:VCARD\nVERSION:3.0\nN:Gruber;Ana;;;\nFN:Ana Gruber\n"))
        XCTAssertTrue(v.contains("ORG:Nex\\, GmbH"))
        XCTAssertTrue(v.contains("EMAIL;TYPE=INTERNET:ana@example.org"))
        XCTAssertTrue(v.hasSuffix("END:VCARD"))
    }

    func testEmailSMSPhone() {
        var c = QRContent(type: .email)
        c.email = "a@b.c"; c.subject = "Hi there"; c.body = "x&y"
        XCTAssertEqual(c.payload, "mailto:a@b.c?subject=Hi%20there&body=x%26y")
        c.type = .sms; c.phone = "+43 660 123"; c.body = "Hello"
        XCTAssertEqual(c.payload, "SMSTO:+43660123:Hello")
        c.type = .phone
        XCTAssertEqual(c.payload, "tel:+43660123")
    }

    func testLocationAndSocial() {
        var c = QRContent(type: .location)
        c.latitude = "48.2082"; c.longitude = "16.3738"
        XCTAssertEqual(c.payload, "https://maps.apple.com/?ll=48.2082,16.3738")
        c.useAppleMaps = false
        XCTAssertEqual(c.payload, "geo:48.2082,16.3738")
        c.type = .social; c.platform = .instagram; c.text = "@nex"
        XCTAssertEqual(c.payload, "https://www.instagram.com/nex")
        c.platform = .mastodon; c.text = "nex@fosstodon.org"
        XCTAssertEqual(c.payload, "https://fosstodon.org/@nex")
        c.platform = .whatsapp; c.text = "+43 660 1234"
        XCTAssertEqual(c.payload, "https://wa.me/436601234")
    }

    func testEventUsesUTC() {
        var c = QRContent(type: .event)
        c.eventTitle = "Launch"
        c.eventStart = Date(timeIntervalSince1970: 1_800_000_000)
        c.eventEnd = Date(timeIntervalSince1970: 1_800_003_600)
        XCTAssertTrue(c.payload.contains("DTSTART:20270115T080000Z"))
        XCTAssertTrue(c.payload.contains("DTEND:20270115T090000Z"))
    }

    func testMissingFields() {
        XCTAssertNotNil(QRContent(type: .wifi).missing)
        var c = QRContent(type: .location)
        c.latitude = "x"; c.longitude = "1"
        XCTAssertNotNil(c.missing)
    }
}

final class CodeMatrixTests: XCTestCase {
    func testQRVersion1HasFindersInTheRightCorners() throws {
        let m = try CodeGenerator.matrix(for: "A", symbology: .qr, correction: .L)
        XCTAssertEqual(m.width, 21)
        XCTAssertEqual(m.height, 21)
        XCTAssertEqual(m.qrVersion, 1)
        XCTAssertTrue(m.hasFinder(x: 0, y: 0))
        XCTAssertTrue(m.hasFinder(x: 14, y: 0))
        XCTAssertTrue(m.hasFinder(x: 0, y: 14))
        XCTAssertFalse(m.hasFinder(x: 14, y: 14))
        // Timing pattern alternates on row 6 between the finders.
        XCTAssertEqual((8...12).map { m[$0, 6] }, [true, false, true, false, true])
    }

    func testHigherCorrectionMakesBiggerCode() throws {
        let text = String(repeating: "https://example.com/", count: 4)
        let low = try CodeGenerator.matrix(for: text, symbology: .qr, correction: .L)
        let high = try CodeGenerator.matrix(for: text, symbology: .qr, correction: .H)
        XCTAssertGreaterThan(high.width, low.width)
    }

    func testOtherSymbologies() throws {
        let aztec = try CodeGenerator.matrix(for: "Hello", symbology: .aztec)
        XCTAssertEqual(aztec.width, aztec.height)
        XCTAssertGreaterThanOrEqual(aztec.width, 15)
        let pdf = try CodeGenerator.matrix(for: "Hello", symbology: .pdf417)
        XCTAssertGreaterThan(pdf.width, pdf.height)
        let c128 = try CodeGenerator.matrix(for: "ABC-123", symbology: .code128)
        XCTAssertEqual(c128.height, 1)
        XCTAssertTrue(c128[0, 0])
        XCTAssertThrowsError(try CodeGenerator.matrix(for: "Grüße", symbology: .code128))
        XCTAssertThrowsError(try CodeGenerator.matrix(for: "", symbology: .qr))
    }

    func testEAN13() throws {
        XCTAssertEqual(EAN13.checkDigit([4, 0, 0, 6, 3, 8, 1, 3, 3, 3, 9, 3]), 1)
        XCTAssertEqual(EAN13.digits("400638133393"), "4006381333931")
        XCTAssertNoThrow(try EAN13.normalize("4006381333931"))
        XCTAssertThrowsError(try EAN13.normalize("4006381333932"))
        XCTAssertThrowsError(try EAN13.normalize("12ab"))
        let bits = try EAN13.bits("4006381333931")
        XCTAssertEqual(bits.count, 95)
        XCTAssertTrue(bits.hasPrefix("101"))
        XCTAssertTrue(bits.hasSuffix("101"))
        XCTAssertEqual(String(bits.dropFirst(45).prefix(5)), "01010")
        // UPC-A 036000291452 as EAN-13 with a leading zero.
        XCTAssertNoThrow(try EAN13.normalize("0036000291452"))
    }

    func testGeometryAndSVG() throws {
        let m = try CodeGenerator.matrix(for: "NexUtility", symbology: .qr)
        var style = CodeStyle()
        style.moduleShape = .dots
        style.eyeFrame = .leaf
        style.caption = "Scan <me>"
        let g = CodeGeometry(matrix: m, style: style)
        XCTAssertFalse(g.dataPath.isEmpty)
        XCTAssertFalse(g.eyeFramePath.isEmpty)
        XCTAssertFalse(g.eyeBallPath.isEmpty)
        let svg = CodeLayout(geometry: g).svg(logoPNG: nil)
        XCTAssertTrue(svg.hasPrefix("<svg xmlns=\"http://www.w3.org/2000/svg\""))
        XCTAssertTrue(svg.contains("fill-rule=\"evenodd\""))
        XCTAssertTrue(svg.contains("Scan &lt;me&gt;"))
        XCTAssertTrue(svg.hasSuffix("</svg>\n"))
        // Every shape draws for every module style.
        for shape in ModuleShape.allCases {
            style.moduleShape = shape
            XCTAssertFalse(CodeGeometry(matrix: m, style: style).dataPath.isEmpty, shape.rawValue)
        }
    }

    func testLogoForcesHighCorrectionAndCentres() throws {
        var style = CodeStyle()
        style.logoPNG = Data([0x89])
        XCTAssertEqual(style.effectiveCorrection, .H)
        let m = try CodeGenerator.matrix(for: "https://example.com", symbology: .qr, correction: .H)
        let r = try XCTUnwrap(CodeGeometry(matrix: m, style: style).logoRect)
        XCTAssertEqual(r.midX, Double(m.width) / 2, accuracy: 0.001)
        XCTAssertEqual(r.midY, Double(m.height) / 2, accuracy: 0.001)
    }

    func testLibrarySearch() {
        var c = QRContent(type: .wifi)
        c.ssid = "Office"
        let d = QRDocument(name: "Guest", content: c, style: CodeStyle())
        XCTAssertTrue(d.matches("office"))
        XCTAssertTrue(d.matches("wi-fi"))
        XCTAssertFalse(d.matches("printer"))
    }
}
