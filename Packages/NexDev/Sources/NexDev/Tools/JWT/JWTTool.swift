import SwiftUI
import NexCore
import NexUI

/// Developer › JWT Decoder.
public enum JWTTool {
    public static let id = "developer.jwt"
    public static let info = ToolInfo(
        id: id, title: "JWT Decoder",
        subtitle: "Read a JSON Web Token's header and claims, see expiry, check the signature",
        symbol: "key.viewfinder", category: .developer,
        keywords: ["jwt", "json web token", "bearer", "token", "decode", "claims", "exp", "signature", "hs256", "rs256", "es256", "oauth", "id token"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { JWTView() } }

    static let sample = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6Ik5leFV0aWxpdHkiLCJpYXQiOjE3NjUzNjA4MDAsImV4cCI6MTc5NjkwMDgwMH0.placeholder"
}

struct JWTView: View {
    @State private var token = DemoMode.isActive ? JWTTool.sample : ""
    @State private var key = ""
    @State private var base64Secret = false

    var body: some View {
        ToolScreen {
            TextInputEditor(text: $token, placeholder: "Paste a token (eyJ…), with or without “Bearer”", minHeight: 110)
        } options: {
            Text("Signature check (optional)").font(.subheadline.weight(.semibold))
            TextField("HMAC secret or PEM public key", text: $key, axis: .vertical)
                .lineLimit(2...8).font(.caption.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
            Toggle("Secret is Base64", isOn: $base64Secret)
            Text("Nothing leaves the device. Never paste a production private key anywhere.").font(.caption).foregroundStyle(.secondary)
        } result: {
            if token.isEmpty {
                HintText("Paste a JWT to decode it.")
            } else {
                switch Result(catching: { try JWTDecoder.decode(token) }) {
                case .failure(let e): ErrorText(e.localizedDescription)
                case .success(let jwt): decoded(jwt)
                }
            }
        }
    }

    @ViewBuilder private func decoded(_ jwt: DecodedJWT) -> some View {
        HStack {
            Label(jwt.algorithm, systemImage: "signature").font(.callout.weight(.semibold))
            Spacer()
            statusBadge(jwt.timeStatus())
        }
        if !key.isEmpty {
            switch JWTDecoder.verify(jwt, key: key, secretIsBase64: base64Secret) {
            case .valid: Label("Signature verified", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            case .invalid: Label("Signature does NOT match this key", systemImage: "xmark.seal.fill").foregroundStyle(.red)
            case .unsupported(let m), .keyError(let m): Label(m, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        Text("Claims").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        ForEach(jwt.claims) { c in
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(c.label).font(.caption.weight(.semibold))
                    if c.label != c.key { Text(c.key).font(.caption2.monospaced()).foregroundStyle(.tertiary) }
                    Spacer()
                    CopyButton(c.value).labelStyle(.iconOnly).buttonStyle(.borderless)
                }
                Text(c.value).font(.callout.monospaced()).textSelection(.enabled)
                if let d = c.date {
                    Text("\(d.formatted(date: .abbreviated, time: .standard)) · \(d.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        DisclosureGroup("Header JSON") {
            OutputTextView(text: JSONWriter.write(jwt.header), fileName: "header.json")
        }
        DisclosureGroup("Payload JSON") {
            OutputTextView(text: JSONWriter.write(jwt.payload), fileName: "payload.json")
        }
    }

    @ViewBuilder private func statusBadge(_ s: DecodedJWT.TimeStatus) -> some View {
        switch s {
        case .valid: Label("Not expired", systemImage: "clock.badge.checkmark").foregroundStyle(.green).font(.caption.weight(.semibold))
        case .expired(let d): Label("Expired \(d.formatted(.relative(presentation: .named)))", systemImage: "clock.badge.xmark").foregroundStyle(.red).font(.caption.weight(.semibold))
        case .notYetValid(let d): Label("Valid \(d.formatted(.relative(presentation: .named)))", systemImage: "clock").foregroundStyle(.orange).font(.caption.weight(.semibold))
        case .noExpiry: Label("No expiry", systemImage: "infinity").foregroundStyle(.secondary).font(.caption.weight(.semibold))
        }
    }
}
