import Foundation
import CryptoKit
#if canImport(Security)
import Security
#endif

public struct DecodedJWT: Sendable {
    public let header: JSONValue
    public let payload: JSONValue
    public let headerText: String
    public let payloadText: String
    public let signature: Data
    public let signingInput: Data
    public var algorithm: String { if case .string(let a) = header["alg"] ?? .null { return a }; return "none" }

    public struct Claim: Sendable, Identifiable {
        public var id: String { key }
        public let key: String
        public let label: String
        public let value: String
        public let date: Date?
    }

    static let claimNames: [String: String] = [
        "iss": "Issuer", "sub": "Subject", "aud": "Audience", "exp": "Expires", "nbf": "Not before", "iat": "Issued at",
        "jti": "Token ID", "name": "Name", "email": "Email", "scope": "Scope", "azp": "Authorized party", "nonce": "Nonce",
        "auth_time": "Authenticated at", "sid": "Session ID", "roles": "Roles", "kid": "Key ID",
    ]

    public var claims: [Claim] {
        guard case .object(let o) = payload else { return [] }
        return o.map { pair -> Claim in
            let k = pair.key, v = pair.value
            var date: Date?
            if ["exp", "nbf", "iat", "auth_time", "updated_at"].contains(k), case .number(let n) = v, let t = Double(n) {
                date = Date(timeIntervalSince1970: t)
            }
            let text: String
            if case .string(let s) = v { text = s } else { text = JSONWriter.write(v, indent: .minified) }
            return Claim(key: k, label: Self.claimNames[k] ?? k, value: text, date: date)
        }
    }

    public enum TimeStatus: Equatable, Sendable { case valid, expired(Date), notYetValid(Date), noExpiry }

    public func timeStatus(now: Date = Date()) -> TimeStatus {
        let exp: Date? = { if case .number(let n) = payload["exp"] ?? .null, let t = Double(n) { return Date(timeIntervalSince1970: t) }; return nil }()
        let nbf: Date? = { if case .number(let n) = payload["nbf"] ?? .null, let t = Double(n) { return Date(timeIntervalSince1970: t) }; return nil }()
        if let nbf, now < nbf { return .notYetValid(nbf) }
        if let exp { return now >= exp ? .expired(exp) : .valid }
        return .noExpiry
    }
}

public enum SignatureCheck: Equatable, Sendable {
    case valid
    case invalid
    case unsupported(String)
    case keyError(String)
}

public enum JWTDecoder {
    public static func decode(_ raw: String) throws -> DecodedJWT {
        var token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.lowercased().hasPrefix("bearer ") { token = String(token.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 || parts.count == 5 else {
            throw CodecError("A JWT has three parts separated by dots (header.payload.signature). This has \(parts.count).")
        }
        if parts.count == 5 { throw CodecError("This is an encrypted token (JWE). Its contents can't be read without the private key.") }
        func part(_ i: Int, _ name: String) throws -> (JSONValue, String) {
            guard let d = try? Codecs.base64Decode(String(parts[i])) else { throw CodecError("The \(name) isn't valid Base64URL.") }
            let text = String(decoding: d, as: UTF8.self)
            guard let v = try? JSONParser.parse(text, lenient: false).value else { throw CodecError("The \(name) isn't JSON.") }
            return (v, text)
        }
        let (h, ht) = try part(0, "header")
        let (p, pt) = try part(1, "payload")
        let sig = parts[2].isEmpty ? Data() : ((try? Codecs.base64Decode(String(parts[2]))) ?? Data())
        return DecodedJWT(header: h, payload: p, headerText: ht, payloadText: pt, signature: sig,
                          signingInput: Data("\(parts[0]).\(parts[1])".utf8))
    }

    /// Checks the signature with an HMAC secret (HS*) or a PEM public key (RS*, PS*, ES*).
    public static func verify(_ jwt: DecodedJWT, key: String, secretIsBase64: Bool = false) -> SignatureCheck {
        let alg = jwt.algorithm
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return .keyError("Enter a secret or public key.") }
        switch alg {
        case "HS256", "HS384", "HS512":
            let secret: Data
            if secretIsBase64 { guard let d = try? Codecs.base64Decode(k) else { return .keyError("The secret isn't valid Base64.") }; secret = d }
            else { secret = Data(key.utf8) }
            let sk = SymmetricKey(data: secret)
            let mac: Data
            switch alg {
            case "HS256": mac = Data(HMAC<SHA256>.authenticationCode(for: jwt.signingInput, using: sk))
            case "HS384": mac = Data(HMAC<SHA384>.authenticationCode(for: jwt.signingInput, using: sk))
            default: mac = Data(HMAC<SHA512>.authenticationCode(for: jwt.signingInput, using: sk))
            }
            return mac == jwt.signature ? .valid : .invalid
        case "ES256":
            do {
                let pub = try P256.Signing.PublicKey(pemRepresentation: k)
                let sig = try P256.Signing.ECDSASignature(rawRepresentation: jwt.signature)
                return pub.isValidSignature(sig, for: SHA256.hash(data: jwt.signingInput)) ? .valid : .invalid
            } catch { return .keyError("Paste the EC P-256 public key in PEM format (-----BEGIN PUBLIC KEY-----).") }
        case "ES384":
            do {
                let pub = try P384.Signing.PublicKey(pemRepresentation: k)
                let sig = try P384.Signing.ECDSASignature(rawRepresentation: jwt.signature)
                return pub.isValidSignature(sig, for: SHA384.hash(data: jwt.signingInput)) ? .valid : .invalid
            } catch { return .keyError("Paste the EC P-384 public key in PEM format.") }
        case "ES512":
            do {
                let pub = try P521.Signing.PublicKey(pemRepresentation: k)
                let sig = try P521.Signing.ECDSASignature(rawRepresentation: jwt.signature)
                return pub.isValidSignature(sig, for: SHA512.hash(data: jwt.signingInput)) ? .valid : .invalid
            } catch { return .keyError("Paste the EC P-521 public key in PEM format.") }
        case "RS256", "RS384", "RS512", "PS256", "PS384", "PS512":
            #if canImport(Security)
            guard let der = pemBody(k) else { return .keyError("Paste the RSA public key in PEM format (-----BEGIN PUBLIC KEY-----).") }
            let pkcs1 = stripSPKI(der) ?? der
            let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
            var err: Unmanaged<CFError>?
            guard let secKey = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &err) else {
                return .keyError("This isn't a readable RSA public key.")
            }
            let algo: SecKeyAlgorithm
            switch alg {
            case "RS256": algo = .rsaSignatureMessagePKCS1v15SHA256
            case "RS384": algo = .rsaSignatureMessagePKCS1v15SHA384
            case "RS512": algo = .rsaSignatureMessagePKCS1v15SHA512
            case "PS256": algo = .rsaSignatureMessagePSSSHA256
            case "PS384": algo = .rsaSignatureMessagePSSSHA384
            default: algo = .rsaSignatureMessagePSSSHA512
            }
            let ok = SecKeyVerifySignature(secKey, algo, jwt.signingInput as CFData, jwt.signature as CFData, &err)
            return ok ? .valid : .invalid
            #else
            return .unsupported(alg)
            #endif
        case "none":
            return .unsupported("This token isn't signed (alg none). Don't trust its contents.")
        default:
            return .unsupported("Checking \(alg) signatures isn't supported.")
        }
    }

    static func pemBody(_ pem: String) -> Data? {
        let body = pem.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
        return Data(base64Encoded: body.filter { !$0.isWhitespace })
    }

    /// SubjectPublicKeyInfo → the inner PKCS#1 RSAPublicKey (SecKey wants PKCS#1).
    static func stripSPKI(_ der: Data) -> Data? {
        let b = [UInt8](der)
        var i = 0
        func readLen() -> Int? {
            guard i < b.count else { return nil }
            var len = Int(b[i]); i += 1
            if len & 0x80 != 0 {
                let n = len & 0x7F
                guard n <= 4, i + n <= b.count else { return nil }
                len = 0
                for _ in 0..<n { len = len << 8 | Int(b[i]); i += 1 }
            }
            return len
        }
        guard b.first == 0x30 else { return nil }
        i = 1
        guard readLen() != nil, i < b.count, b[i] == 0x30 else { return nil }
        i += 1
        guard let algLen = readLen() else { return nil }
        let algStart = i
        // rsaEncryption OID 1.2.840.113549.1.1.1
        let oid: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]
        guard algStart + oid.count <= b.count, Array(b[algStart..<algStart + oid.count]) == oid else { return nil }
        i = algStart + algLen
        guard i < b.count, b[i] == 0x03 else { return nil }
        i += 1
        guard let bitLen = readLen(), i < b.count else { return nil }
        i += 1 // unused-bits byte
        let end = min(b.count, i + bitLen - 1)
        return Data(b[i..<end])
    }
}
