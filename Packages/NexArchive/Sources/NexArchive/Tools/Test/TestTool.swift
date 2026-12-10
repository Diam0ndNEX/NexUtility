import SwiftUI
import NexCore
import NexUI

/// Archives › Test Archive: integrity check without extracting.
public enum TestTool {
    public static let id = "archives.test"
    public static let info = ToolInfo(
        id: id,
        title: "Test Archive",
        subtitle: "Check that every file in an archive decodes and its checksum matches, without extracting",
        symbol: "checkmark.seal",
        category: .archives,
        keywords: ["test", "verify", "integrity", "crc", "check", "corrupt", "damaged", "zip", "rar", "7z", "tar"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { TestToolView() } }
}

struct TestToolView: View {
    var initial: [[URL]] = []
    @State private var archives: [[URL]] = []
    @State private var options = TestOperation.Options()
    @State private var reports: [TestOperation.ArchiveReport] = []
    @State private var error: String?
    @State private var askPassword = false
    @State private var wrongPassword = false
    @State private var password: String?

    var body: some View {
        ToolScreen(runTitle: "Test", canRun: !archives.isEmpty, run: { await test() }) {
            ArchiveInput(archives: $archives)
        } options: {
            Picker("Name Encoding", selection: $options.encoding) {
                ForEach(NameEncoding.allCases) { Text($0.title).tag($0) }
            }
        } result: {
            if let error { ErrorText(error) }
            ToolJobProgress(toolID: TestTool.id)
            ForEach(reports) { r in
                VStack(alignment: .leading, spacing: 4) {
                    Label(r.name, systemImage: r.isOK ? "checkmark.seal.fill" : "xmark.seal.fill")
                        .foregroundStyle(r.isOK ? .green : .red)
                    if let e = r.error {
                        Text(e).font(.footnote)
                    } else {
                        Text(r.isOK ? "All \(r.entries) files OK · \(ByteFormat.string(Int64(clamping: r.bytes)))"
                             : "\(r.problems.count) of \(r.entries) files damaged").font(.footnote).foregroundStyle(.secondary)
                    }
                    ProblemList(problems: r.problems)
                }
            }
            if reports.isEmpty, error == nil, archives.isEmpty {
                Text("Choose archives to check. Nothing is written.").foregroundStyle(.secondary)
            }
        }
        .acceptsFileDrops { archives = ArchiveFiles.group($0) }
        .passwordPrompt(isPresented: $askPassword, wrong: wrongPassword) { pw in password = pw; Task { await test() } }
        .onChange(of: archives) { password = nil; reports = []; error = nil }
        .onAppear {
            if archives.isEmpty {
                if !initial.isEmpty { archives = initial } else if let demo = DemoSamples.archive() { archives = [[demo]] }
            }
        }
    }

    private func test() async {
        error = nil
        reports = []
        let op = TestOperation(archives: archives, password: password)
        do {
            reports = try await JobRunner.shared.run(op, options: options, title: "Test \(archives.count == 1 ? archives[0].first?.lastPathComponent ?? "archive" : "\(archives.count) archives")") { rs in
                JobSummary(rs.allSatisfy(\.isOK) ? "All archives OK" : "\(rs.filter { !$0.isOK }.count) archive(s) with problems")
            }
            if reports.allSatisfy(\.isOK) { Haptics.success() } else { Haptics.error() }
        } catch let e as ArchiveError where e.isPasswordProblem {
            wrongPassword = e == .wrongPassword || password != nil
            askPassword = true
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
