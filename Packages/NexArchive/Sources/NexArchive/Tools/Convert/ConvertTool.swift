import SwiftUI
import NexCore
import NexUI

/// Archives › Convert Archive.
public enum ConvertTool {
    public static let id = "archives.convert"
    public static let info = ToolInfo(
        id: id,
        title: "Convert Archive",
        subtitle: "Repack rar, 7z, zip, tar and others into another format, optionally with a new password",
        symbol: "arrow.triangle.2.circlepath",
        category: .archives,
        keywords: ["convert", "repack", "rar to zip", "7z to zip", "zip to 7z", "tar.gz", "change format", "recompress"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ConvertToolView() } }
}

struct ConvertToolView: View {
    @State private var archives: [[URL]] = []
    @State private var options = OptionsStore.load("convert", ConvertOperation.Options())
    @State private var newPassword = ""
    @State private var result: CreateResult?
    @State private var error: String?
    @State private var askPassword = false
    @State private var wrongPassword = false
    @State private var password: String?

    var body: some View {
        ToolScreen(runTitle: "Convert to \(options.create.format.title)", canRun: !archives.isEmpty, run: { await convert() }) {
            ArchiveInput(archives: $archives)
        } options: {
            Picker("New Format", selection: $options.create.format) {
                ForEach(ArchiveFormat.multiFile + [.gz, .xz, .zst]) { Text($0.title).tag($0) }
            }
            if options.create.format.supportsLevel {
                Stepper("Compression: \(options.create.level)", value: $options.create.level, in: 0...9)
            }
            if options.create.format.supportsPassword {
                SecureField("New Password (optional)", text: $newPassword)
                if options.create.format == .sevenZip, !newPassword.isEmpty { Toggle("Encrypt File Names", isOn: $options.create.encryptNames) }
            }
            Picker("Save To", selection: $options.create.destination) {
                ForEach(CreateDestination.allCases) { Text($0.title).tag($0) }
            }
            Picker("Name Encoding", selection: $options.encoding) {
                ForEach(NameEncoding.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Delete Original After", isOn: $options.deleteOriginal)
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: ConvertTool.id)
            if let r = result {
                Label("Converted · \(ByteFormat.string(Int64(clamping: r.inputBytes))) → \(ByteFormat.string(Int64(clamping: r.outputBytes)))",
                      systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                ForEach(r.notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                ResultFilesView(r.files)
            }
        }
        .acceptsFileDrops { archives = ArchiveFiles.group($0) }
        .passwordPrompt(isPresented: $askPassword, wrong: wrongPassword) { pw in password = pw; Task { await convert() } }
        .onChange(of: options) { OptionsStore.save("convert", options) }
        .onChange(of: archives) { password = nil; result = nil; error = nil }
    }

    private func convert() async {
        error = nil
        result = nil
        let op = ConvertOperation(archives: archives, password: password, newPassword: newPassword.isEmpty ? nil : newPassword)
        do {
            result = try await JobRunner.shared.run(op, options: options, title: "Convert to \(options.create.format.title)", background: true) { r in
                JobSummary("Converted \(r.files.count) archive(s)", outputs: r.files)
            }
            Haptics.success()
        } catch let e as ArchiveError where e.isPasswordProblem {
            wrongPassword = e == .wrongPassword || password != nil
            askPassword = true
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            Haptics.error()
        }
    }
}
