import SwiftUI
import NexCore
import NexUI

/// Developer › Password Strength and Generator.
public enum PasswordTool {
    public static let id = "developer.password"
    public static let info = ToolInfo(
        id: id, title: "Password Strength and Generator",
        subtitle: "Check how hard a password is to guess, offline; make random passwords and passphrases",
        symbol: "key.horizontal", category: .developer,
        keywords: ["password", "strength", "checker", "entropy", "crack time", "generator", "random password", "passphrase",
                   "diceware", "pwned", "breach", "hibp", "zxcvbn", "passwort"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { PasswordToolView() } }
}

struct PasswordToolView: View {
    enum Mode: String, CaseIterable, Identifiable { case check = "Check", generate = "Generate"; var id: String { rawValue } }
    enum Kind: String, CaseIterable, Identifiable { case password = "Random characters", passphrase = "Passphrase"; var id: String { rawValue } }

    @State private var mode: Mode = .check
    @State private var password = ""
    @State private var reveal = false
    @State private var pwned: String?
    @State private var checkingPwned = false
    @State private var kind: Kind = .passphrase
    @State private var options = PasswordGenerator.Options()
    @State private var generated: [String] = []

    var body: some View {
        ToolScreen {
            Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            if mode == .check {
                HStack {
                    Group {
                        if reveal { TextField("Password to check", text: $password) } else { SecureField("Password to check", text: $password) }
                    }
                    .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never).textContentType(.password)
                    Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless).accessibilityLabel(reveal ? "Hide" : "Show")
                }
                Label("Checked on this device. Nothing is sent anywhere.", systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("Kind", selection: $kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
            }
        } options: {
            if mode == .generate {
                if kind == .password {
                    Stepper("Length: \(options.length)", value: $options.length, in: 6...128)
                    Toggle("Lowercase a–z", isOn: $options.lower)
                    Toggle("Uppercase A–Z", isOn: $options.upper)
                    Toggle("Digits 0–9", isOn: $options.digits)
                    Toggle("Symbols !@#…", isOn: $options.symbols)
                    Toggle("Avoid look-alikes (l 1 I O 0)", isOn: $options.avoidAmbiguous)
                } else {
                    Stepper("Words: \(options.words)", value: $options.words, in: 3...12)
                    Picker("Separator", selection: $options.separator) {
                        Text("Dash -").tag("-"); Text("Space").tag(" "); Text("Dot .").tag("."); Text("Underscore _").tag("_"); Text("None").tag("")
                    }
                    Toggle("Capitalize words", isOn: $options.capitalize)
                    Toggle("Add a digit", isOn: $options.addNumber)
                }
            } else {
                HintText("Strength is estimated like the zxcvbn method: common passwords, words, names, keyboard patterns, sequences, repeats and dates count for very little.")
            }
        } result: {
            if mode == .check { checkResult } else { generateResult }
        }
        .onAppear {
            if generated.isEmpty { regenerate() }
            if DemoMode.isActive && password.isEmpty { password = "Summer2024!"; reveal = true }
        }
        .onChange(of: options) { regenerate() }
        .onChange(of: kind) { regenerate() }
        .onChange(of: password) { pwned = nil }
    }

    @ViewBuilder private var checkResult: some View {
        if password.isEmpty {
            HintText("Type a password to see how long it would take to guess.")
        } else {
            let r = PasswordStrength.evaluate(password)
            HStack(spacing: 12) {
                Text(r.label).font(.title2.weight(.bold))
                StrengthBar(score: r.score)
            }
            ValueRow("Online attack (100 guesses per hour)", PasswordStrength.crackTime(r.seconds(guessesPerSecond: 100.0 / 3600)))
            ValueRow("Stolen database, slow hash (10,000/s)", PasswordStrength.crackTime(r.seconds(guessesPerSecond: 1e4)))
            ValueRow("Stolen database, fast hash (10 billion/s)", PasswordStrength.crackTime(r.seconds(guessesPerSecond: 1e10)))
            ValueRow("Estimated guesses", String(format: "10^%.1f", r.log10Guesses))
            ValueRow("Length", "\(password.count) characters")
            ForEach(r.warnings, id: \.self) { w in Label(w, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            ForEach(r.suggestions, id: \.self) { s in Label(s, systemImage: "lightbulb").font(.callout).foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 6) {
                Button { Task { await checkBreaches() } } label: {
                    Label(checkingPwned ? "Checking…" : "Check Known Data Breaches", systemImage: "exclamationmark.lock")
                }
                .disabled(checkingPwned)
                if let pwned { Text(pwned).font(.callout).foregroundStyle(pwned.hasPrefix("Found") ? .red : .green) }
                HintText("Optional, uses Have I Been Pwned. Only the first 5 characters of the password's SHA-1 hash are sent; the password never leaves this device.")
            }
        }
    }

    @ViewBuilder private var generateResult: some View {
        let bits = kind == .password ? PasswordGenerator.passwordBits(options) : PasswordGenerator.passphraseBits(options)
        ForEach(generated, id: \.self) { p in
            HStack {
                Text(p).font(.body.monospaced()).textSelection(.enabled).lineLimit(2).minimumScaleFactor(0.7)
                Spacer()
                Button { Clipboard.copy(p); Haptics.success() } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).accessibilityLabel("Copy")
            }
        }
        ValueRow("Strength", String(format: "%.0f bits of randomness", bits))
        ValueRow("Guessing at 10 billion per second", PasswordStrength.crackTime(pow(2, bits) / 2 / 1e10))
        Button { regenerate(); Haptics.tap() } label: { Label("Make New Ones", systemImage: "arrow.clockwise") }
        Button { password = generated.first ?? ""; mode = .check } label: { Label("Check the First One", systemImage: "checkmark.shield") }
            .buttonStyle(.borderless)
    }

    private func regenerate() {
        generated = (0..<5).map { _ in kind == .password ? PasswordGenerator.password(options) : PasswordGenerator.passphrase(options) }
    }

    private func checkBreaches() async {
        checkingPwned = true
        defer { checkingPwned = false }
        do {
            let n = try await PasswordStrength.pwnedCount(password)
            pwned = n > 0 ? "Found in \(n.formatted()) breached passwords. Don't use it." : "Not found in known breaches."
            if n > 0 { Haptics.error() } else { Haptics.success() }
        } catch {
            pwned = "Couldn't reach the service: \(error.localizedDescription)"
        }
    }
}
