import SwiftUI
import NexCore
import NexUI

/// Developer › Timestamp Converter.
public enum TimestampTool {
    public static let id = "developer.timestamp"
    public static let info = ToolInfo(
        id: id, title: "Timestamp Converter",
        subtitle: "Unix seconds, ms, µs, ns, ISO 8601, RFC 2822, Excel and custom formats in any time zone",
        symbol: "clock.arrow.2.circlepath", category: .developer,
        keywords: ["unix time", "epoch", "timestamp", "iso 8601", "rfc 2822", "rfc 3339", "milliseconds", "date format",
                   "time zone", "utc", "gmt", "excel date", "week number", "day of year", "world clock", "dateformatter"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { TimestampView() } }
}

struct TimestampView: View {
    enum Mode: String, CaseIterable, Identifiable { case single = "Convert", batch = "Batch"; var id: String { rawValue } }
    @State private var input = DemoMode.isActive ? "1765360800" : ""
    @State private var mode: Mode = .single
    @State private var unit: EpochUnit = .auto
    @AppStorage("dev.timestamp.zone") private var zoneID = TimeZone.current.identifier
    @AppStorage("dev.timestamp.format") private var customFormat = "dd.MM.yyyy HH:mm:ss"
    @AppStorage("dev.timestamp.clocks") private var clocks = "UTC,America/New_York,Asia/Tokyo"
    @State private var pickedDate = Date()
    @State private var addingZone = false

    private var zone: TimeZone { TimeZone(identifier: zoneID) ?? .current }

    var body: some View {
        ToolScreen {
            Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
            if mode == .single {
                TextField("Timestamp or date, e.g. 1765360800 or 2026-12-10T10:00:00Z", text: $input)
                    .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .keyboardType(.numbersAndPunctuation)
                HStack {
                    Button("Now") { input = String(Int(Date().timeIntervalSince1970)) }
                    Button("Paste") { if let s = Clipboard.string { input = s } }
                    Spacer()
                    DatePicker("Pick", selection: $pickedDate).labelsHidden()
                        .onChange(of: pickedDate) { input = String(Int(pickedDate.timeIntervalSince1970)) }
                }
                .buttonStyle(.bordered)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    HStack {
                        Text("Now").font(.caption).foregroundStyle(.secondary)
                        Text("\(Int(ctx.date.timeIntervalSince1970))").font(.callout.monospaced().monospacedDigit())
                        Spacer()
                        CopyButton(String(Int(ctx.date.timeIntervalSince1970))).labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
            } else {
                TextInputEditor(text: $input, placeholder: "One timestamp or date per line (or CSV with it in the first column)")
            }
        } options: {
            Picker("Input unit", selection: $unit) { ForEach(EpochUnit.allCases) { Text($0.title).tag($0) } }
            Picker("Time zone", selection: $zoneID) {
                ForEach(zoneChoices, id: \.self) { Text($0.replacingOccurrences(of: "_", with: " ")).tag($0) }
            }
            TextField("Custom format", text: $customFormat).font(.callout.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
            Text("Patterns: yyyy MM dd HH mm ss SSS EEE Z zzz").font(.caption).foregroundStyle(.secondary)
        } result: {
            if mode == .batch {
                if input.isEmpty { HintText("Each line gets an ISO 8601 date appended as a new column.") }
                else { OutputTextView(text: TimestampConverter.batch(input, unit: unit, zone: zone), fileName: "converted.csv") }
            } else if input.isEmpty {
                HintText("Type a Unix timestamp (seconds, ms, µs or ns), an ISO date, an RFC 2822 date or “now”.")
            } else if let p = TimestampConverter.parse(input, unit: unit, zone: zone) {
                Label("Read as \(p.interpretation)", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
                ForEach(TimestampConverter.rows(for: p.date, zone: zone, customFormat: customFormat)) { r in ValueRow(r.label, r.value) }
                worldClock(p.date)
            } else {
                ErrorText("This doesn't look like a timestamp or a date format I know. Try ISO 8601 like 2026-12-10T10:00:00Z.")
            }
        }
        .sheet(isPresented: $addingZone) {
            ZonePicker { id in
                var list = clockList
                if !list.contains(id) { list.append(id) }
                clocks = list.joined(separator: ",")
            }
        }
    }

    private var clockList: [String] { clocks.split(separator: ",").map(String.init).filter { TimeZone(identifier: $0) != nil } }

    private var zoneChoices: [String] {
        var ids = ["UTC", TimeZone.current.identifier, "Europe/Vienna", "Europe/London", "America/New_York", "America/Los_Angeles", "Asia/Tokyo"]
        ids += TimeZone.knownTimeZoneIdentifiers.sorted()
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    @ViewBuilder private func worldClock(_ date: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("World clock").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button { addingZone = true } label: { Image(systemName: "plus.circle") }.buttonStyle(.borderless)
                    .accessibilityLabel("Add time zone")
            }
            ForEach(clockList, id: \.self) { id in
                if let tz = TimeZone(identifier: id) {
                    HStack {
                        Text(id.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? id)
                        Spacer()
                        Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: tz)))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .swipeActions { Button("Remove", role: .destructive) { clocks = clockList.filter { $0 != id }.joined(separator: ",") } }
                    .contextMenu { Button("Remove", role: .destructive) { clocks = clockList.filter { $0 != id }.joined(separator: ",") } }
                }
            }
        }
    }
}

struct ZonePicker: View {
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    var body: some View {
        NavigationStack {
            List(TimeZone.knownTimeZoneIdentifiers.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query.replacingOccurrences(of: " ", with: "_")) }, id: \.self) { id in
                Button { onPick(id); dismiss() } label: {
                    HStack {
                        Text(id.replacingOccurrences(of: "_", with: " "))
                        Spacer()
                        Text(TimestampConverter.offsetString(TimeZone(identifier: id)?.secondsFromGMT() ?? 0)).foregroundStyle(.secondary).font(.caption)
                    }
                }
            }
            .searchable(text: $query)
            .navigationTitle("Add Time Zone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
