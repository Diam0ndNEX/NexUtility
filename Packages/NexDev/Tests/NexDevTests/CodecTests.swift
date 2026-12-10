import Foundation
import Testing
@testable import NexDev

@Suite struct CodecTests {
    // RFC 4648 section 10 vectors.
    @Test func base64AndBase32() throws {
        let vectors = [("", "", ""), ("f", "Zg==", "MY======"), ("fo", "Zm8=", "MZXQ===="), ("foo", "Zm9v", "MZXW6==="),
                       ("foob", "Zm9vYg==", "MZXW6YQ="), ("fooba", "Zm9vYmE=", "MZXW6YTB"), ("foobar", "Zm9vYmFy", "MZXW6YTBOI======")]
        for (plain, b64, b32) in vectors {
            #expect(try Codec.base64.encode(plain) == b64)
            #expect(try Codec.base32.encode(plain) == b32)
            #expect(try Codec.base64.decode(b64) == plain)
            #expect(try Codec.base32.decode(b32) == plain)
        }
    }

    @Test func base64URLAndLenient() throws {
        #expect(try Codec.base64url.encode("ÿÿ>") == "w7_Dvz4")
        #expect(try Codec.base64.decode("w7_Dvz4") == "ÿÿ>")
        #expect(try Codec.base64.decode(" Zm9v\nYmFy ") == "foobar")
        #expect(throws: CodecError.self) { try Codec.base64.decode("!!!") }
    }

    @Test func hexBinaryOctal() throws {
        #expect(try Codec.hex.encode("Hi") == "4869")
        #expect(try Codec.hex.decode("0x48 0x69") == "Hi")
        #expect(try Codec.binary.encode("A") == "01000001")
        #expect(try Codec.binary.decode("0100000101000010") == "AB")
        #expect(try Codec.octal.encode("A") == "101")
        #expect(throws: CodecError.self) { try Codec.hex.decode("abc") }
    }

    @Test func charsets() throws {
        #expect(try Codec.hex.encode("é", charset: .latin1) == "e9")
        #expect(try Codec.hex.encode("é", charset: .utf8) == "c3a9")
        #expect(try Codec.hex.encode("A", charset: .utf16) == "0041")
        #expect(throws: CodecError.self) { try Codec.hex.encode("€", charset: .latin1) }
    }

    @Test func url() throws {
        #expect(try Codec.url.encode("a b&c=ü") == "a%20b%26c%3D%C3%BC")
        #expect(try Codec.urlForm.encode("a b") == "a+b")
        #expect(try Codec.urlForm.decode("a+b%21") == "a b!")
    }

    @Test func html() throws {
        #expect(try Codec.html.encode("<a href=\"x\">'&'</a>") == "&lt;a href=&quot;x&quot;&gt;&#39;&amp;&#39;&lt;/a&gt;")
        #expect(try Codec.html.decode("&lt;b&gt; &euro;&#8364;&#x20AC; &unknown; &") == "<b> €€€ &unknown; &")
    }

    @Test func unicode() throws {
        #expect(try Codec.unicode.encode("é😀") == "\\u00E9\\uD83D\\uDE00")
        #expect(try Codec.unicode.decode("\\u00e9\\uD83D\\uDE00\\u{1F600}\\n U+00E9") == "é😀😀\n é")
    }

    @Test func quotedPrintable() throws {
        #expect(try Codec.quotedPrintable.encode("Grüße = gut") == "Gr=C3=BC=C3=9Fe =3D gut")
        #expect(try Codec.quotedPrintable.decode("Gr=C3=BC=C3=9Fe =3D=\r\n gut") == "Grüße = gut")
    }

    // RFC 3492 sample strings.
    @Test func punycode() throws {
        #expect(try Punycode.encode("münchen") == "mnchen-3ya")
        #expect(try Punycode.decode("mnchen-3ya") == "münchen")
        #expect(try Punycode.encode("bücher") == "bcher-kva")
        #expect(try Punycode.encode("他们为什么不说中文") == "ihqwcrb4cv8a8dqg056pqjye")
        #expect(try Punycode.decode("ihqwcrb4cv8a8dqg056pqjye") == "他们为什么不说中文")
        #expect(try Codec.punycode.encode("https://www.münchen.de/path") == "https://www.xn--mnchen-3ya.de/path")
        #expect(try Codec.punycode.decode("xn--bcher-kva.example") == "bücher.example")
    }

    @Test func rot13AndMorse() throws {
        #expect(try Codec.rot13.encode("Hello, World!") == "Uryyb, Jbeyq!")
        #expect(try Codec.morse.encode("SOS hi") == "... --- ... / .... ..")
        #expect(try Codec.morse.decode("... --- ... / .... ..") == "SOS HI")
    }

    @Test func detection() {
        #expect(Codec.detect("SGVsbG8gd29ybGQ=").contains(.base64))
        #expect(Codec.detect("a%20b").first == .url)
        #expect(Codec.detect("01001000 01101001").first == .binary)
        #expect(Codec.detect("&lt;b&gt;").contains(.html))
        #expect(Codec.detect("... --- ...").first == .morse)
    }

    @Test func fileSignatures() {
        #expect(FileSignature.type(of: Data([0x89, 0x50, 0x4E, 0x47, 0, 0])) == .png)
        #expect(FileSignature.type(of: Data([0x25, 0x50, 0x44, 0x46])) == .pdf)
        #expect(FileSignature.type(of: Data([1, 2, 3])) == .data)
    }
}
