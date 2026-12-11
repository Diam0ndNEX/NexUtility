import SwiftUI
import NexCore
import NexUI

/// Device › Storage Speed Test.
public enum StorageSpeedTool {
    public static let id = "device.storage-speed"
    public static let info = ToolInfo(
        id: id, title: "Storage Speed Test",
        subtitle: "Sequential and random 4K read and write speed of the built-in storage",
        symbol: "internaldrive", category: .device,
        keywords: ["disk speed", "ssd", "nand", "flash", "read speed", "write speed", "iops", "4k", "benchmark", "storage benchmark"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { StorageSpeedView() } }
}

struct StorageSpeedView: View {
    @State private var options = StorageSpeedOperation.Options()
    @State private var result: StorageSpeedResult?
    @State private var previous: StorageSpeedResult?
    @State private var error: String?
    @State private var runner = JobRunner.shared
    @AppStorage("device.storageSpeed.last") private var lastJSON = ""

    var body: some View {
        ToolScreen(runTitle: "Start Test", run: { await run() }) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Writes a temporary file, reads it back, then does random 4 KB reads and writes. The file is deleted afterwards.", systemImage: "info.circle")
                    .font(.callout)
                if let s = StorageStats.snapshot() {
                    Text("\(ByteCount.string(s.availableNow)) free on \(s.marketingSize)").font(.caption).foregroundStyle(.secondary)
                }
            }
        } options: {
            Picker("Test file size", selection: $options.sizeMiB) {
                Text("256 MB").tag(256)
                Text("1 GB").tag(1024)
                Text("4 GB").tag(4096)
            }
            Picker("Random test length", selection: $options.randomSeconds) {
                Text("2 s").tag(2.0)
                Text("3 s").tag(3.0)
                Text("5 s").tag(5.0)
            }
            Text("Bigger files are more accurate; 1 GB is a good balance.").font(.caption).foregroundStyle(.secondary)
        } result: {
            if let job = runner.activeJobs.first(where: { $0.toolID == StorageSpeedTool.id }) {
                ProgressView(value: job.progress.fraction ?? 0) { Text(job.progress.message).font(.caption) }
                Button("Cancel", role: .cancel) { job.cancel() }
            }
            if let error { ErrorText(error) }
            if let r = result {
                speedRow("Sequential write", r.sequentialWrite, previous?.sequentialWrite, symbol: "arrow.down.doc")
                speedRow("Sequential read", r.sequentialRead, previous?.sequentialRead, symbol: "arrow.up.doc")
                speedRow("Random 4K write", r.randomWrite, previous?.randomWrite, symbol: "shuffle", iops: r.randomWriteIOPS)
                speedRow("Random 4K read", r.randomRead, previous?.randomRead, symbol: "shuffle", iops: r.randomReadIOPS)
                Text("Tested with \(ByteCount.string(r.fileSize)) on \(r.date.formatted(date: .abbreviated, time: .shortened)). Results vary a little between runs and drop when the device is hot or nearly full.")
                    .font(.caption).foregroundStyle(.secondary)
                ShareLink(item: Self.text(r)) { Label("Share Results", systemImage: "square.and.arrow.up") }
            } else if error == nil && runner.activeJobs.isEmpty {
                Text("Tap Start Test. It takes about 15 seconds.").foregroundStyle(.secondary)
            }
        }
        .onAppear {
            if let data = lastJSON.data(using: .utf8), let r = try? NexJSON.decoder.decode(StorageSpeedResult.self, from: data) {
                result = r
            }
        }
    }

    private func speedRow(_ title: String, _ value: Double, _ old: Double?, symbol: String, iops: Double? = nil) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Self.speed(value)).font(.headline.monospacedDigit())
                if let iops { Text(String(format: "%.0f IOPS", iops)).font(.caption).foregroundStyle(.secondary) }
                if let old, old > 0 {
                    let change = (value - old) / old * 100
                    Text(String(format: "%+.0f %% vs last run", change)).font(.caption2).foregroundStyle(abs(change) < 10 ? Color.secondary : (change > 0 ? Color.green : Color.orange))
                }
            }
        }
    }

    static func speed(_ bps: Double) -> String {
        bps >= 1_000_000_000 ? String(format: "%.2f GB/s", bps / 1_000_000_000) : String(format: "%.0f MB/s", bps / 1_000_000)
    }

    static func text(_ r: StorageSpeedResult) -> String {
        """
        NexUtility storage speed (\(DeviceCatalog.displayName(for: DeviceCatalog.identifier)))
        Sequential write: \(speed(r.sequentialWrite))
        Sequential read: \(speed(r.sequentialRead))
        Random 4K write: \(speed(r.randomWrite)) (\(Int(r.randomWriteIOPS)) IOPS)
        Random 4K read: \(speed(r.randomRead)) (\(Int(r.randomReadIOPS)) IOPS)
        File: \(ByteCount.string(r.fileSize)), \(r.date.formatted())
        """
    }

    private func run() async {
        error = nil
        previous = result
        do {
            let r = try await runner.run(StorageSpeedOperation(), options: options, title: "Storage speed") {
                JobSummary("Write \(Self.speed($0.sequentialWrite)), read \(Self.speed($0.sequentialRead))")
            }
            result = r
            if let data = try? NexJSON.encoder.encode(r) { lastJSON = String(decoding: data, as: UTF8.self) }
            CheckupStore.shared.set(StorageSpeedTool.id, .passed, note: "Write \(Self.speed(r.sequentialWrite)), read \(Self.speed(r.sequentialRead))")
            NotificationCenter.default.post(name: .nexCheckupVerdict, object: StorageSpeedTool.id)
            Haptics.success()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            Haptics.error()
        }
    }
}
