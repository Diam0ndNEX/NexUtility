import SwiftUI
import NexCore
import NexUI

/// Documents › Hash and Checksum. Also the reference tool for contributors: it shows the
/// operation/view split, ToolScreen, JobRunner, presets-ready Codable options and tests.
public enum HashTool {
    public static let id = "documents.hash"

    public static let info = ToolInfo(
        id: id,
        title: "Hash and Checksum",
        subtitle: "MD5, SHA-1, SHA-256/384/512 and CRC32 for files or text, with compare",
        symbol: "number.square",
        category: .documents,
        keywords: ["md5", "sha", "sha1", "sha256", "sha512", "crc", "crc32", "checksum", "verify", "digest", "integrity"]
    )

    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { HashToolView() } }
}

struct HashToolView: View {
    enum Mode: String, CaseIterable, Identifiable { case files = "Files", text = "Text"; var id: String { rawValue } }

    @State private var mode: Mode = DemoMode.isActive ? .text : .files
    @State private var text = DemoMode.isActive ? "NexUtility" : ""
    @State private var files: [URL] = []
    @State private var options = HashOperation.Options(algorithms: [.md5, .sha1, .sha256])
    @State private var expected = ""
    @State private var results: [HashResult] = []
    @State private var error: String?
    @State private var runner = JobRunner.shared

    var body: some View {
        ToolScreen(runTitle: "Calculate", canRun: canRun, run: mode == .files ? { await calculate() } : nil) {
            Picker("Input", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if mode == .files {
                FilePickerButton("Choose Files") { files = $0; results = [] }
                ForEach(files, id: \.self) { Label($0.lastPathComponent, systemImage: "doc").lineLimit(1) }
                if !files.isEmpty { Button("Clear", role: .destructive) { files = []; results = [] } }
            } else {
                TextField("Text to hash", text: $text, axis: .vertical)
                    .lineLimit(3...10)
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
        } options: {
            ForEach(HashAlgorithm.allCases) { alg in
                Toggle(alg.title, isOn: Binding(
                    get: { options.algorithms.contains(alg) },
                    set: { on in if on { options.algorithms.insert(alg) } else { options.algorithms.remove(alg) } }
                ))
            }
            Toggle("Uppercase", isOn: $options.uppercase)
            TextField("Compare with checksum", text: $expected)
                .font(.callout.monospaced())
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        } result: {
            if let error { ErrorText(error) }
            if let job = runner.activeJobs.first(where: { $0.toolID == HashTool.id }) {
                ProgressView(value: job.progress.fraction ?? 0) { Text(job.progress.message).font(.caption) }
                Button("Cancel", role: .cancel) { job.cancel() }
            }
            if !expected.isEmpty, !results.isEmpty {
                if let m = HashOperation.match(expected, in: results) {
                    Label("Matches \(m.1.title) of \(m.0)", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                } else {
                    Label("No result matches the checksum", systemImage: "xmark.seal.fill").foregroundStyle(.red)
                }
            }
            ForEach(results) { r in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(r.name) · \(ByteFormat.string(r.size))").font(.subheadline.weight(.semibold))
                    ForEach(HashAlgorithm.allCases.filter { r.digests[$0] != nil }) { alg in
                        ValueRow(alg.title, r.digests[alg] ?? "")
                    }
                }
            }
            if results.isEmpty && error == nil && runner.activeJobs.isEmpty {
                Text(mode == .files ? "Choose files, then Calculate." : "Type or paste text.")
                    .foregroundStyle(.secondary)
            }
        }
        .acceptsFileDrops { urls in mode = .files; files = urls; results = [] }
        .onChange(of: text) { if mode == .text { Task { await calculate() } } }
        .onChange(of: options) { if mode == .text { Task { await calculate() } } }
        .task { if DemoMode.isActive { await calculate() } }
        .onChange(of: mode) { results = []; error = nil; if mode == .text { Task { await calculate() } } }
    }

    private var canRun: Bool {
        !options.algorithms.isEmpty && (mode == .files ? !files.isEmpty : true)
    }

    private func calculate() async {
        error = nil
        if mode == .text {
            // Live: no history entry for every keystroke.
            let op = HashOperation(input: .text(text))
            let ctx = JobContext(workspace: FileManager.default.temporaryDirectory) { _ in }
            do { results = try await op.run(options: options, context: ctx) } catch { self.error = error.localizedDescription }
            return
        }
        let op = HashOperation(input: .files(files))
        let count = files.count
        do {
            results = try await runner.run(op, options: options, title: count == 1 ? files[0].lastPathComponent : "\(count) files") {
                JobSummary("Hashed \($0.count) file\($0.count == 1 ? "" : "s")")
            }
            Haptics.success()
        } catch is CancellationError {
            results = []
        } catch {
            self.error = error.localizedDescription
            Haptics.error()
        }
    }
}
