import SwiftUI
import NexCore
import NexUI

/// Archives › Split and Join.
public enum SplitJoinTool {
    public static let id = "archives.split-join"
    public static let info = ToolInfo(
        id: id,
        title: "Split and Join",
        subtitle: "Cut any big file into numbered parts, or put .001, .002… parts back together",
        symbol: "square.split.2x1",
        category: .archives,
        keywords: ["split", "join", "merge", "combine", "parts", "001", "volumes", "chunk", "fat32", "email size", "hjsplit"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { SplitJoinToolView() } }
}

struct SplitJoinToolView: View {
    @State private var files: [URL] = []
    @State private var options = OptionsStore.load("split-join", SplitJoinOperation.Options())
    @State private var customMB = ""
    @State private var outputs: [URL] = []
    @State private var error: String?

    var body: some View {
        ToolScreen(runTitle: options.mode.title, canRun: canRun, run: { await run() }) {
            Picker("Mode", selection: $options.mode) {
                ForEach(SplitJoinOperation.Mode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            FilePickerButton(options.mode == .split ? "Choose File" : "Choose All Parts", multiple: options.mode == .join) {
                files = options.mode == .join ? SplitJoinOperation.order($0) : Array($0.prefix(1))
                outputs = []
            }
            ForEach(files, id: \.self) { u in
                HStack {
                    Label(u.lastPathComponent, systemImage: "doc").lineLimit(1)
                    Spacer()
                    Text(ByteFormat.string(Int64(CreateOperation.size(of: u)))).font(.caption).foregroundStyle(.secondary)
                }
            }
            if options.mode == .join, !files.isEmpty {
                let missing = ArchiveFiles.missingParts(files)
                if !missing.isEmpty { ErrorText("Part \(missing.map(String.init).joined(separator: ", ")) is missing.") }
            }
        } options: {
            if options.mode == .split {
                Picker("Part Size", selection: $options.partSize) {
                    ForEach(SplitSize.presets.filter { $0.bytes > 0 }) { Text($0.title).tag($0.bytes) }
                    if !SplitSize.presets.contains(where: { $0.bytes == options.partSize }) {
                        Text("\(options.partSize / 1_000_000) MB").tag(options.partSize)
                    }
                }
                HStack {
                    TextField("Custom size in MB", text: $customMB).keyboardType(.numberPad)
                    Button("Use") { if let mb = UInt64(customMB), mb > 0 { options.partSize = mb * 1_000_000 } }
                        .disabled(UInt64(customMB) == nil)
                }
                if let f = files.first {
                    let size = CreateOperation.size(of: f)
                    let parts = options.partSize > 0 ? (size + options.partSize - 1) / options.partSize : 0
                    Text("\(parts) parts").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("Parts are joined in number order into one file in NexUtility Output.").font(.footnote).foregroundStyle(.secondary)
            }
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: SplitJoinTool.id)
            if !outputs.isEmpty {
                Label(options.mode == .split ? "\(outputs.count) parts" : "Joined", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                ResultFilesView(outputs)
            }
        }
        .onChange(of: options) { OptionsStore.save("split-join", options) }
        .onChange(of: options.mode) { files = []; outputs = []; error = nil }
    }

    private var canRun: Bool { options.mode == .split ? files.count == 1 : files.count >= 2 }

    private func run() async {
        error = nil
        outputs = []
        let op = SplitJoinOperation(files: files)
        do {
            outputs = try await JobRunner.shared.run(op, options: options, title: "\(options.mode.title) \(files.first?.lastPathComponent ?? "")",
                                                     background: true) { urls in
                JobSummary(urls.count > 1 ? "Split into \(urls.count) parts" : "Joined \(urls.first?.lastPathComponent ?? "")", outputs: urls)
            }
            Haptics.success()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            Haptics.error()
        }
    }
}
