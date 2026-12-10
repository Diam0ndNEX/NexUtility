import SwiftUI
import NexCore
import NexUI

/// Documents › PDF Password.
public enum PasswordTool {
    public static let id = "documents.pdf-password"
    public static let info = ToolInfo(
        id: id,
        title: "PDF Password",
        subtitle: "Add, change or remove a PDF password and printing, copying and editing restrictions",
        symbol: "key",
        category: .documents,
        keywords: ["pdf", "password", "encrypt", "decrypt", "protect", "unlock", "remove password", "restrictions",
                   "permissions", "secure", "owner password"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { PasswordToolView() } }
}

struct PasswordToolView: View {
    @State private var sources = DocsRun.demoSources(0)
    @State private var options = PasswordOperation.Options()
    @State private var confirm = ""
    @State private var result: DocsResult?
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: options.mode == .add ? "Protect" : "Remove Password", canRun: canRun, run: { await run() }) {
            DocsFileList(sources: $sources)
            if options.mode == .remove {
                Text("Unlock each file with its password (tap the lock). The saved copy opens without one.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } options: {
            Picker("Action", selection: $options.mode) {
                ForEach(PasswordOperation.Mode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if options.mode == .add {
                SecureField("Password to Open", text: $options.security.openPassword)
                SecureField("Repeat Password", text: $confirm)
                if !confirm.isEmpty, confirm != options.security.openPassword {
                    Text("The passwords don't match.").font(.caption).foregroundStyle(.red)
                }
                SecureField("Owner Password (optional)", text: $options.security.ownerPassword)
                Text("The owner password unlocks the restrictions below. Leave it empty to use the same password.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Allow Printing", isOn: $options.security.allowPrinting)
                Toggle("Allow Copying Text", isOn: $options.security.allowCopying)
                Toggle("Allow Editing Pages", isOn: $options.security.allowEditing)
                Toggle("Allow Comments and Forms", isOn: $options.security.allowComments)
            }
            DocsOutputSection(output: $options.output)
        } result: {
            DocsResultSection(toolID: PasswordTool.id, result: result, error: error,
                              emptyHint: options.mode == .add ? "Add PDFs and type a password." : "Add protected PDFs and unlock them.")
        }
        .acceptsFileDrops { urls in sources += urls.map { PDFSource(url: $0) } }
        .onChange(of: options.mode) { _, mode in
            if options.output.nameTemplate == "{name} protected" || options.output.nameTemplate == "{name} unlocked" {
                options.output.nameTemplate = mode == .add ? "{name} protected" : "{name} unlocked"
            }
        }
    }

    private var canRun: Bool {
        guard !sources.isEmpty else { return false }
        if options.mode == .remove { return true }
        let s = options.security
        if !s.openPassword.isEmpty, confirm != s.openPassword { return false }
        return s.isActive
    }

    private func run() async {
        result = nil
        (result, error) = await DocsRun.run(PasswordOperation(sources: sources), options: options, title: DocsRun.title(sources))
    }
}
