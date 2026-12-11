import SwiftUI
import UniformTypeIdentifiers
import NexCore
import NexUI

/// Device › Battery Health and Crash Logs.
public enum AnalyticsLogTool {
    public static let id = "device.battery-health"
    public static let info = ToolInfo(
        id: id, title: "Battery Health and Crash Logs",
        subtitle: "Reads your Analytics files for battery cycle count and capacity, and lists crashes and panics",
        symbol: "stethoscope", category: .device,
        keywords: ["battery health", "cycle count", "maximum capacity", "analytics", "ips", "crash log", "panic", "jetsam",
                   "diagnostics", "log analyzer", "mah", "design capacity"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { AnalyticsLogView() } }
}

struct AnalyticsLogView: View {
    @State private var battery: BatteryHealthReport?
    @State private var crashes: [CrashReport] = []
    @State private var fileCount = 0
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        DevicePage {
            DeviceCard("How to get the files", symbol: "list.number") {
                Text("1. Open Settings › Privacy & Security › Analytics & Improvements › Analytics Data.\n2. Open the newest file that starts with \"Analytics-\", tap Share, then Save to Files.\n3. Crash reports are the other files in that list; save the ones you want.\n4. Choose them below. Several at once is fine.")
                    .font(.callout)
                Text("Nothing appears in that list? Turn on Share iPhone Analytics in the same screen and check again tomorrow.")
                    .font(.caption).foregroundStyle(.secondary)
                FilePickerButton("Choose Analytics Files", types: [.item], multiple: true) { urls in Task { await load(urls) } }
                    .buttonStyle(.borderedProminent)
            }
            if loading { ProgressView("Reading…") }
            if let error { ErrorText(error) }
            if let b = battery {
                if b.isEmpty {
                    UnavailableNote(title: "No battery data in these files",
                                    reason: "Battery values are in the daily \"Analytics-\" file (not the crash reports). Pick the newest one.",
                                    symbol: "battery.0percent")
                } else {
                    batteryCard(b)
                }
            }
            if !crashes.isEmpty { crashCard }
            if fileCount > 0 && crashes.isEmpty && battery?.isEmpty != false {
                Text("Read \(fileCount) file\(fileCount == 1 ? "" : "s").").font(.caption).foregroundStyle(.secondary)
            }
        }
        .acceptsFileDrops { urls in Task { await load(urls) } }
    }

    private func batteryCard(_ b: BatteryHealthReport) -> some View {
        DeviceCard("Battery health", symbol: "battery.100percent", trailing: b.sourceDate.map { "From \($0.formatted(date: .abbreviated, time: .omitted))" }) {
            if let h = b.estimatedHealth {
                HStack(alignment: .firstTextBaseline) {
                    Text(percentText(h)).font(.system(size: 48, weight: .bold, design: .rounded))
                        .foregroundStyle(h >= 0.8 ? .green : .orange)
                    Text(b.maximumCapacityPercent != nil ? "maximum capacity" : "estimated from mAh").foregroundStyle(.secondary)
                }
                Text(h >= 0.8 ? "Healthy. Apple considers 80 % or more normal." : "Below 80 %: Apple suggests a battery service.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let c = b.cycleCount { InfoLine("Charge cycles", "\(c)") }
            if let v = b.nominalChargeCapacity { InfoLine("Full charge capacity", "\(v) mAh") }
            if let v = b.rawMaxCapacity { InfoLine("Raw maximum capacity", "\(v) mAh") }
            if let v = b.designCapacity ?? b.maximumFCC { InfoLine(b.designCapacity != nil ? "Design capacity" : "Max FCC", "\(v) mAh") }
            if let v = b.healthMetric { InfoLine("Health metric", "\(v)") }
            if let v = b.averageTemperature { InfoLine("Average temperature", "\(v) °C") }
            CopyButton(summary(b), title: "Copy Summary")
        }
    }

    private var crashCard: some View {
        let groups = Dictionary(grouping: crashes, by: \.name).sorted { $0.value.count > $1.value.count }
        return DeviceCard("Reports", symbol: "exclamationmark.triangle", trailing: "\(crashes.count)") {
            ForEach(groups, id: \.key) { name, reports in
                DisclosureGroup {
                    ForEach(reports.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }) { r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.kind).font(.callout)
                            Text([r.date?.formatted(date: .abbreviated, time: .shortened), r.osVersion, r.file].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                } label: {
                    HStack {
                        Text(name).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(reports.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            if crashes.contains(where: { $0.kind == "Kernel panic" }) {
                Label("Kernel panics restart the whole device. Several in a short time can point to a hardware fault.", systemImage: "exclamationmark.octagon")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func summary(_ b: BatteryHealthReport) -> String {
        var lines = ["Battery health (\(DeviceCatalog.displayName(for: DeviceCatalog.identifier)))"]
        if let h = b.estimatedHealth { lines.append("Capacity: \(percentText(h))") }
        if let c = b.cycleCount { lines.append("Cycles: \(c)") }
        if let v = b.nominalChargeCapacity { lines.append("Full charge capacity: \(v) mAh") }
        return lines.joined(separator: "\n")
    }

    private func load(_ urls: [URL]) async {
        loading = true
        defer { loading = false }
        error = nil
        let result: (BatteryHealthReport, [CrashReport], Int, [String]) = await Task.detached {
            var reports: [BatteryHealthReport] = []
            var crashes: [CrashReport] = []
            var failed: [String] = []
            for url in urls {
                let text: String? = SecurityScoped.access(url) { () -> String? in
                    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                    return String(decoding: data, as: UTF8.self)
                }
                guard let text else { failed.append(url.lastPathComponent); continue }
                var b = AnalyticsLogParser.battery(in: text)
                b.sourceDate = AnalyticsLogParser.dateFromFileName(url.lastPathComponent)
                if !b.isEmpty { reports.append(b) }
                if let c = AnalyticsLogParser.crash(in: text, fileName: url.lastPathComponent), !c.kind.hasPrefix("Analytics") {
                    crashes.append(c)
                }
            }
            return (AnalyticsLogParser.merge(reports), crashes, urls.count, failed)
        }.value
        battery = result.0
        crashes = result.1
        fileCount = result.2
        if !result.3.isEmpty { error = "Couldn't read: \(result.3.joined(separator: ", "))" }
    }
}
