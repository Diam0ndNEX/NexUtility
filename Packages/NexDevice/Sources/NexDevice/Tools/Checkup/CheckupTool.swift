import SwiftUI
import UIKit
import NexCore
import NexUI

/// Device › Guided Checkup and Report.
public enum CheckupTool {
    public static let id = "device.checkup"
    public static let info = ToolInfo(
        id: id, title: "Guided Checkup",
        subtitle: "Walks through the hardware tests one by one and makes a PDF or text report",
        symbol: "checklist", category: .device,
        keywords: ["checkup", "diagnostics", "hardware test", "report", "pdf", "used iphone", "buying", "selling", "inspection", "health check"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { CheckupView() } }
}

struct CheckupView: View {
    @State private var store = CheckupStore.shared
    @State private var mode: CheckupMode = .quick
    @State private var custom: Set<String> = Set(HardwareTests.all.filter(\.inQuick).map(\.id))
    @State private var showingRun = false
    @State private var showNetwork = false
    @State private var shareURL: URL?
    @State private var error: String?
    @State private var confirmReset = false

    var body: some View {
        DevicePage {
            if store.isRunning, let p = store.state.position {
                DeviceCard("Checkup in progress", symbol: "playpause") {
                    Text("Step \(p + 1) of \(store.runTests.count): \(store.runTests[safe: p]?.title ?? "")").font(.callout)
                    HStack {
                        Button("Resume", systemImage: "play.fill") { showingRun = true }.buttonStyle(.borderedProminent)
                        Button("End", role: .destructive) { store.finish() }.buttonStyle(.bordered)
                    }
                }
            }
            DeviceCard("New checkup", symbol: "checklist") {
                Picker("Mode", selection: $mode) { ForEach(CheckupMode.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented)
                Text(modeDescription).font(.caption).foregroundStyle(.secondary)
                if mode == .custom {
                    ForEach(HardwareTests.all) { t in
                        Toggle(isOn: Binding(get: { custom.contains(t.id) }, set: { on in if on { custom.insert(t.id) } else { custom.remove(t.id) } })) {
                            Label(t.title, systemImage: t.symbol)
                        }
                    }
                }
                Button {
                    store.start(mode: mode, custom: custom)
                    showingRun = true
                } label: {
                    Label("Start \(HardwareTests.tests(for: mode, custom: custom).count) Tests", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(HardwareTests.tests(for: mode, custom: custom).isEmpty)
            }
            DeviceCard("Results", symbol: "list.bullet.clipboard", trailing: CheckupReport.summary(lines)) {
                ForEach(HardwareTests.all) { t in
                    let r = store.record(t.id)
                    HStack {
                        Label(t.title, systemImage: t.symbol)
                        Spacer()
                        if let r {
                            Image(systemName: r.verdict.symbol).foregroundStyle(color(r.verdict))
                                .accessibilityLabel(r.verdict.title)
                        } else {
                            Text("Not run").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .font(.callout)
                }
                Button("Network Health Check", systemImage: "network") { showNetwork = true }
                    .disabled(ToolRegistry.shared.tool(id: "network.health") == nil)
                HStack {
                    Button("Export PDF", systemImage: "doc.richtext") { exportPDF() }
                    Button("Export Text", systemImage: "doc.plaintext") { exportText() }
                    Spacer()
                    Button("Reset", role: .destructive) { confirmReset = true }
                }
                .buttonStyle(.borderless)
                .padding(.top, 4)
            }
            if let error { ErrorText(error) }
        }
        .fullScreenCover(isPresented: $showingRun) { CheckupRunView() }
        .sheet(isPresented: $showNetwork) {
            NavigationStack {
                if let tool = ToolRegistry.shared.tool(id: "network.health") {
                    tool.makeView()
                        .navigationTitle(tool.info.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showNetwork = false } } }
                }
            }
        }
        .sheet(item: Binding(get: { shareURL.map(IdentifiedURL.init) }, set: { shareURL = $0?.url })) { ShareSheet(items: [$0.url]) }
        .confirmationDialog("Clear all checkup results?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Clear Results", role: .destructive) { store.clearAll() }
        }
    }

    private var lines: [CheckupReport.Line] { CheckupReport.lines(results: store.results) }

    private var modeDescription: String {
        switch mode {
        case .quick: "Display, touch, speakers and microphones, cameras and buttons. About 5 minutes."
        case .full: "Every hardware test plus storage speed. About 15 minutes."
        case .custom: "Pick the tests you want."
        }
    }

    private func color(_ v: TestVerdict) -> Color {
        switch v {
        case .passed: .green
        case .failed: .red
        default: .secondary
        }
    }

    private var device: String { DeviceCatalog.displayName(for: DeviceCatalog.identifier) }

    private func fileURL(_ ext: String) -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return FileManager.default.temporaryDirectory.appendingPathComponent("NexUtility Report \(device) \(f.string(from: Date())).\(ext)")
    }

    private func exportPDF() {
        let url = fileURL("pdf")
        do {
            try CheckupReport.pdf(device: device, date: Date(), info: SystemInfoCollector.collect(), lines: lines, to: url)
            shareURL = url
        } catch { self.error = "Couldn't make the PDF: \(error.localizedDescription)" }
    }

    private func exportText() {
        let url = fileURL("txt")
        do {
            try CheckupReport.text(device: device, date: Date(), info: SystemInfoCollector.collect(), lines: lines)
                .write(to: url, atomically: true, encoding: .utf8)
            shareURL = url
        } catch { self.error = "Couldn't write the report: \(error.localizedDescription)" }
    }
}

/// Full-screen walk through the tests of the current run.
struct CheckupRunView: View {
    @State private var store = CheckupStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let p = store.state.position, let test = store.runTests[safe: p], let tool = ToolRegistry.shared.tool(id: test.id) {
                    tool.makeView()
                        .id(test.id)
                        .navigationTitle("\(p + 1)/\(store.runTests.count) · \(test.title)")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Back", systemImage: "chevron.left") { store.move(to: p - 1) }.disabled(p == 0)
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Skip") {
                                    if store.record(test.id) == nil { store.set(test.id, .skipped) }
                                    store.advance()
                                }
                            }
                        }
                } else {
                    finished
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nexCheckupVerdict)) { n in
            guard let id = n.object as? String, let p = store.state.position, store.runTests[safe: p]?.id == id else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                store.advance()
            }
        }
    }

    private var finished: some View {
        let lines = CheckupReport.lines(results: store.results, tests: store.runTests)
        return VStack(spacing: 16) {
            Image(systemName: lines.contains { $0.verdict == .failed } ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                .font(.system(size: 64))
                .foregroundStyle(lines.contains { $0.verdict == .failed } ? .orange : .green)
            Text("Checkup finished").font(.title2.weight(.bold))
            Text(CheckupReport.summary(lines)).foregroundStyle(.secondary)
            Button("See Results and Export") { dismiss() }.buttonStyle(.borderedProminent)
        }
        .padding()
        .navigationTitle("Checkup")
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
