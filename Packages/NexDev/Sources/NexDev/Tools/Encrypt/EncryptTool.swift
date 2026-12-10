import SwiftUI
import UniformTypeIdentifiers
import NexCore
import NexUI

/// Developer › Encrypt Text and Files.
public enum EncryptTool {
    public static let id = "developer.encrypt"
    public static let info = ToolInfo(
        id: id, title: "Encrypt Text and Files",
        subtitle: "AES-256 with a password: encrypt notes to send, or lock files before storing or sharing them",
        symbol: "lock.doc", category: .developer,
        keywords: ["encrypt", "decrypt", "aes", "aes-256", "gcm", "password", "cipher", "secret message", "secure", "encryption",
                   "pbkdf2", "protect file", "verschlüsseln"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { EncryptToolView() } }
}

struct EncryptToolView: View {
    enum Mode: String, CaseIterable, Identifiable { case text = "Text", files = "Files"; var id: String { rawValue } }

    @State private var mode: Mode = .text
    @State private var input = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var reveal = false
    @State private var output = ""
    @State private var error: String?
    @State private var files: [URL] = []
    @State private var results: [URL] = []
    @State private var busy = false

    private var inputIsEncrypted: Bool { SecureBox.looksEncrypted(input) }
    private var filesAreEncrypted: Bool { !files.isEmpty && files.allSatisfy { f in SecurityScoped.access(f) { SecureBox.isEncryptedFile(f) } } }
    private var decrypting: Bool { mode == .text ? inputIsEncrypted : filesAreEncrypted }
    private var passwordOK: Bool { !password.isEmpty && (decrypting || password == confirm) }

    var body: some View {
        ToolScreen(runTitle: decrypting ? "Decrypt" : "Encrypt", canRun: passwordOK && (mode == .text ? !input.isEmpty : !files.isEmpty) && !busy,
                   run: { await perform() }) {
            Picker("What", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            switch mode {
            case .text:
                TextInputEditor(text: $input, placeholder: "Text to encrypt, or encrypted text to open", monospaced: inputIsEncrypted, minHeight: 120)
                if inputIsEncrypted { Label("Encrypted text found. Enter the password to open it.", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary) }
            case .files:
                FilePickerButton("Choose Files", types: [.item], multiple: true) { files = $0; results = [] }
                ForEach(files, id: \.self) { f in
                    Label(f.lastPathComponent, systemImage: f.pathExtension == SecureBox.fileExtension ? "lock.doc" : "doc").font(.callout).lineLimit(1)
                }
                if !files.isEmpty {
                    Text(filesAreEncrypted ? "These files are encrypted. Enter the password to restore them." : "Each file becomes a .\(SecureBox.fileExtension) file.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } options: {
            Group {
                if reveal { TextField("Password", text: $password) } else { SecureField("Password", text: $password) }
                if !decrypting {
                    if reveal { TextField("Repeat password", text: $confirm) } else { SecureField("Repeat password", text: $confirm) }
                    if !confirm.isEmpty && confirm != password { Text("Passwords don't match.").font(.caption).foregroundStyle(.orange) }
                }
            }
            .textContentType(.password).autocorrectionDisabled().textInputAutocapitalization(.never)
            Toggle("Show password", isOn: $reveal)
            if !decrypting && !password.isEmpty {
                let r = PasswordStrength.evaluate(password)
                HStack {
                    StrengthBar(score: r.score)
                    Text(r.label).font(.caption).foregroundStyle(.secondary)
                }
            }
            Label("There is no way to recover data if the password is lost. NexUtility never stores it.", systemImage: "exclamationmark.shield")
                .font(.caption).foregroundStyle(.secondary)
        } result: {
            if let error { ErrorText(error) }
            if mode == .text && !output.isEmpty {
                OutputTextView(text: output, monospaced: !decryptedLast, fileName: decryptedLast ? "Decrypted.txt" : "Encrypted.txt") { input = output; output = "" }
            }
            if mode == .files && !results.isEmpty { ResultFilesView(results) }
            if mode == .text && output.isEmpty && error == nil {
                HintText("AES-256-GCM with a key made from your password (PBKDF2-SHA256, 600,000 rounds). The result is Base64 text you can paste anywhere; open it here with the same password.")
            }
        }
        .onChange(of: mode) { error = nil }
        .onAppear {
            if DemoMode.isActive && input.isEmpty { input = "Door code for the storage room: 4711. Wi-Fi: Nex Guest / welcome-2027" }
        }
    }

    @State private var decryptedLast = false

    private func perform() async {
        error = nil
        busy = true
        defer { busy = false }
        switch mode {
        case .text:
            let text = input, pw = password, dec = inputIsEncrypted
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try dec ? SecureBox.decrypt(text, password: pw) : SecureBox.encrypt(text, password: pw)
                }.value
                output = result
                decryptedLast = dec
                Haptics.success()
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
        case .files:
            let dec = filesAreEncrypted
            do {
                results = try await JobRunner.shared.run(FileCryptOperation(files: files, password: password),
                                                         options: .init(decrypt: dec),
                                                         title: dec ? "Decrypt \(files.count) file(s)" : "Encrypt \(files.count) file(s)",
                                                         background: true) { urls in
                    JobSummary("\(dec ? "Decrypted" : "Encrypted") \(urls.count) file(s)", outputs: urls)
                }
                Haptics.success()
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
        }
    }
}

struct StrengthBar: View {
    let score: Int
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<5) { i in
                Capsule().fill(i <= score ? color : Color.secondary.opacity(0.2)).frame(height: 6)
            }
        }
        .frame(maxWidth: 160)
        .accessibilityLabel("Strength \(score + 1) of 5")
    }
    var color: Color { [Color.red, .orange, .yellow, .green, .mint][score] }
}
