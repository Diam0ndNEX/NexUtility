import SwiftUI
import UniformTypeIdentifiers
import NexCore
import NexUI

/// Archives › Repair Zip.
public enum RepairTool {
    public static let id = "archives.repair"
    public static let info = ToolInfo(
        id: id,
        title: "Repair Zip",
        subtitle: "Rescue the files of a damaged or cut-off zip into a new, clean archive",
        symbol: "bandage",
        category: .archives,
        keywords: ["repair", "fix", "recover", "corrupt", "damaged", "broken", "zip", "truncated", "central directory"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { RepairToolView() } }
}

struct RepairToolView: View {
    @State private var file: URL?
    @State private var output: RepairOperation.Output?
    @State private var error: String?
    @State private var askPassword = false
    @State private var wrongPassword = false
    @State private var password: String?

    var body: some View {
        ToolScreen(runTitle: "Repair", canRun: file != nil, run: { await repair() }) {
            FilePickerButton("Choose Zip", types: [.zip, .item], multiple: false) { file = $0.first; output = nil; password = nil }
            if let file { Label(file.lastPathComponent, systemImage: "archivebox").lineLimit(1) }
            Text("Reads every file from its local header, so a zip whose end is missing or whose index is broken can still be saved. RAR and 7z repair isn't supported.")
                .font(.footnote).foregroundStyle(.secondary)
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: RepairTool.id)
            if let o = output {
                Label("Recovered \(o.saved) file\(o.saved == 1 ? "" : "s")", systemImage: o.lost.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(o.lost.isEmpty ? .green : .orange)
                ResultFilesView([o.file])
                ProblemList(problems: o.lost)
            }
        }
        .acceptsFileDrops { file = $0.first; output = nil }
        .passwordPrompt(isPresented: $askPassword, wrong: wrongPassword) { pw in password = pw; Task { await repair() } }
    }

    private func repair() async {
        guard let file else { return }
        error = nil
        output = nil
        do {
            output = try await JobRunner.shared.run(RepairOperation(file: file, password: password), options: .init(),
                                                    title: "Repair \(file.lastPathComponent)") { o in
                JobSummary("Recovered \(o.saved) files", outputs: [o.file])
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
