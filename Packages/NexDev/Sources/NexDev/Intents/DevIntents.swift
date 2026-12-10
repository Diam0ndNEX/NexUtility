import AppIntents
import Foundation
import UniformTypeIdentifiers

// Shortcuts actions for the developer and text group. They run without opening the app.

enum IntentCodec: String, AppEnum {
    case base64, base64url, base32, hex, url, html, unicode, punycode, rot13, binary, morse
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Encoding"
    static let caseDisplayRepresentations: [IntentCodec: DisplayRepresentation] = [
        .base64: "Base64", .base64url: "Base64URL", .base32: "Base32", .hex: "Hex", .url: "URL encoding",
        .html: "HTML entities", .unicode: "Unicode escapes", .punycode: "Punycode", .rot13: "ROT13", .binary: "Binary", .morse: "Morse code",
    ]
    var codec: Codec { Codec(rawValue: rawValue) ?? .base64 }
}

struct EncodeTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Encode or Decode Text"
    static let description = IntentDescription("Encodes or decodes text with Base64, hex, URL encoding and more.")
    @Parameter(title: "Text") var text: String
    @Parameter(title: "Encoding", default: .base64) var encoding: IntentCodec
    @Parameter(title: "Decode", default: false) var decode: Bool
    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$decode) \(\.$text) as \(\.$encoding)")
    }
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let c = encoding.codec
        return .result(value: try decode ? c.decode(text) : c.encode(text))
    }
}

struct FormatJSONIntent: AppIntent {
    static let title: LocalizedStringResource = "Format JSON"
    static let description = IntentDescription("Pretty-prints or minifies JSON. Accepts JSON5 and comments.")
    @Parameter(title: "JSON") var json: String
    @Parameter(title: "Minify", default: false) var minify: Bool
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let v = try JSONParser.parse(json).value
        return .result(value: JSONWriter.write(v, indent: minify ? .minified : .two))
    }
}

struct CleanLinksIntent: AppIntent {
    static let title: LocalizedStringResource = "Clean Links"
    static let description = IntentDescription("Removes tracking parameters (utm, fbclid, gclid…) from every link in the text and unwraps redirect links.")
    @Parameter(title: "Text or link") var text: String
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: LinkCleaner.cleanAll(in: text).0)
    }
}

enum IntentCase: String, AppEnum {
    case upper, lower, title, sentence, camel, pascal, snake, kebab, constant
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Case"
    static let caseDisplayRepresentations: [IntentCase: DisplayRepresentation] = [
        .upper: "UPPERCASE", .lower: "lowercase", .title: "Title Case", .sentence: "Sentence case", .camel: "camelCase",
        .pascal: "PascalCase", .snake: "snake_case", .kebab: "kebab-case", .constant: "CONSTANT_CASE",
    ]
}

struct ChangeCaseIntent: AppIntent {
    static let title: LocalizedStringResource = "Change Text Case"
    @Parameter(title: "Text") var text: String
    @Parameter(title: "Case", default: .title) var style: IntentCase
    static var parameterSummary: some ParameterSummary { Summary("Change \(\.$text) to \(\.$style)") }
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: (CaseStyle(rawValue: style.rawValue) ?? .title).apply(text))
    }
}

struct GeneratePasswordIntent: AppIntent {
    static let title: LocalizedStringResource = "Generate Password"
    static let description = IntentDescription("Makes a random password or passphrase on the device.")
    @Parameter(title: "Passphrase (words)", default: false) var passphrase: Bool
    @Parameter(title: "Length or words", default: 20, inclusiveRange: (3, 128)) var length: Int
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        var o = PasswordGenerator.Options()
        if passphrase { o.words = min(length, 12) } else { o.length = max(6, length) }
        return .result(value: passphrase ? PasswordGenerator.passphrase(o) : PasswordGenerator.password(o))
    }
}

struct GenerateQRIntent: AppIntent {
    static let title: LocalizedStringResource = "Make QR Code"
    static let description = IntentDescription("Turns text or a link into a QR code image (PNG). Static: nothing is tracked.")
    @Parameter(title: "Text or link") var text: String
    @Parameter(title: "Size in pixels", default: 1024, inclusiveRange: (128, 4096)) var size: Int
    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let m = try CodeGenerator.matrix(for: text, symbology: .qr, correction: .M)
        let layout = CodeLayout(geometry: CodeGeometry(matrix: m, style: CodeStyle()))
        guard let png = CodeExporter.png(layout, longSide: Double(size)) else { throw CodeError.tooLong }
        return .result(value: IntentFile(data: png, filename: "QR Code.png", type: .png))
    }
}

struct EncryptTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Encrypt or Decrypt Text"
    static let description = IntentDescription("AES-256 with a password. Encrypted text is decrypted; anything else is encrypted.")
    @Parameter(title: "Text") var text: String
    @Parameter(title: "Password") var password: String
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        if SecureBox.looksEncrypted(text) { return .result(value: try SecureBox.decrypt(text, password: password)) }
        return .result(value: try SecureBox.encrypt(text, password: password))
    }
}
