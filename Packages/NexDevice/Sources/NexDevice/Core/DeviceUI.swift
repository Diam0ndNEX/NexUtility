import SwiftUI
import UIKit
import Charts
import NexCore
import NexUI

/// Scrolling page used by the live screens of this group (monitor, sensors, tests): a readable column on
/// iPad, grouped background, dark-first cards.
struct DevicePage<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content }
                .padding()
                .frame(maxWidth: 1000)
                .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

/// A rounded card with an optional header.
struct DeviceCard<Content: View>: View {
    var title: String?
    var symbol: String?
    var trailing: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, symbol: String? = nil, trailing: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.symbol = symbol; self.trailing = trailing; self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if title != nil || trailing != nil {
                HStack {
                    if let title {
                        if let symbol { Label(title, systemImage: symbol).font(.headline) } else { Text(title).font(.headline) }
                    }
                    Spacer()
                    if let trailing { Text(trailing).font(.caption).foregroundStyle(.secondary) }
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Grid that shows 2 columns on iPhone, more on iPad.
struct TileGrid<Content: View>: View {
    var minWidth: CGFloat = 160
    @ViewBuilder var content: Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minWidth), spacing: 12)], spacing: 12) { content }
    }
}

/// A live value tile with an optional sparkline.
struct StatTile: View {
    let title: String
    let symbol: String
    let value: String
    var detail: String = ""
    var tint: Color = .accentColor
    var series: [Double] = []
    var range: ClosedRange<Double>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
            Text(value)
                .font(.title2.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            if !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if series.count > 1 {
                Sparkline(values: series, tint: tint, range: range)
                    .frame(height: 36)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value). \(detail)")
    }
}

/// Small line chart without axes.
struct Sparkline: View {
    let values: [Double]
    var tint: Color = .accentColor
    var range: ClosedRange<Double>? = nil

    var body: some View {
        Chart {
            ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                AreaMark(x: .value("t", i), y: .value("v", v))
                    .foregroundStyle(tint.opacity(0.18).gradient)
                    .interpolationMethod(.monotone)
                LineMark(x: .value("t", i), y: .value("v", v))
                    .foregroundStyle(tint)
                    .lineStyle(StrokeStyle(lineWidth: 1.6))
                    .interpolationMethod(.monotone)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: range ?? Self.autoRange(values))
        .chartLegend(.hidden)
        .accessibilityHidden(true)
    }

    static func autoRange(_ values: [Double]) -> ClosedRange<Double> {
        let lo = values.min() ?? 0, hi = values.max() ?? 1
        if hi - lo < 1e-9 { return (lo - 1)...(hi + 1) }
        let pad = (hi - lo) * 0.1
        return (lo - pad)...(hi + pad)
    }
}

/// Honest "can't do this here" state, used instead of fake numbers.
struct UnavailableNote: View {
    let title: String
    let reason: String
    var symbol: String = "nosign"

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Label/value line used in info cards.
struct InfoLine: View {
    let label: String
    let value: String
    init(_ label: String, _ value: String) { self.label = label; self.value = value }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled).monospacedDigit()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

/// Pass / Fail / Skip bar at the bottom of a hardware test. Records into the checkup store.
struct VerdictBar: View {
    let testID: String
    /// Filled in by tests that can judge themselves (e.g. "All 120 cells touched").
    var autoNote: String = ""
    @State private var store = CheckupStore.shared

    var body: some View {
        let record = store.record(testID)
        VStack(spacing: 8) {
            if let record {
                Label("\(record.verdict.title) · \(record.date.formatted(date: .abbreviated, time: .shortened))",
                      systemImage: record.verdict.symbol)
                    .font(.caption)
                    .foregroundStyle(color(record.verdict))
            }
            HStack(spacing: 10) {
                Button { mark(.failed) } label: { Label("Fail", systemImage: "xmark").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).tint(.red)
                Button { mark(.skipped) } label: { Text("Skip").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                Button { mark(.passed) } label: { Label("Pass", systemImage: "checkmark").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(.green)
            }
            .controlSize(.large)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func mark(_ v: TestVerdict) {
        store.set(testID, v, note: autoNote)
        v == .failed ? Haptics.error() : Haptics.success()
        NotificationCenter.default.post(name: .nexCheckupVerdict, object: testID)
    }

    private func color(_ v: TestVerdict) -> Color {
        switch v {
        case .passed: .green
        case .failed: .red
        case .skipped, .unavailable: .secondary
        }
    }
}

extension Notification.Name {
    /// Posted with the test id when the user sets a verdict (the checkup moves on).
    static let nexCheckupVerdict = Notification.Name("NexCheckupVerdict")
}

extension View {
    /// Adds the Pass / Fail / Skip bar to a hardware test screen.
    func verdictBar(_ testID: String, note: String = "") -> some View {
        safeAreaInset(edge: .bottom) { VerdictBar(testID: testID, autoNote: note) }
    }
}

/// Fixed-size ring buffer for live series.
struct RingSeries: Equatable {
    let capacity: Int
    private(set) var values: [Double] = []
    init(capacity: Int) { self.capacity = max(capacity, 1) }
    mutating func append(_ v: Double) {
        values.append(v)
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }
    var last: Double? { values.last }
    func suffix(_ n: Int) -> [Double] { Array(values.suffix(n)) }
    mutating func removeAll() { values.removeAll() }
}

/// Percent text "42 %".
func percentText(_ fraction: Double, digits: Int = 0) -> String {
    let p = max(min(fraction, 1), 0) * 100
    return String(format: "%.\(digits)f %%", p)
}

extension ProcessInfo.ThermalState {
    var title: String {
        switch self {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }
    var tint: Color {
        switch self {
        case .nominal: .green
        case .fair: .yellow
        case .serious: .orange
        case .critical: .red
        @unknown default: .gray
        }
    }
    var level: Double {
        switch self {
        case .nominal: 0
        case .fair: 1
        case .serious: 2
        case .critical: 3
        @unknown default: 0
        }
    }
    var explanation: String {
        switch self {
        case .nominal: "Normal temperature. Full performance."
        case .fair: "Slightly warm. iOS may start trimming background work."
        case .serious: "Hot. iOS is reducing performance to cool down."
        case .critical: "Very hot. Performance is heavily limited; let the device cool."
        @unknown default: "Unknown state."
        }
    }
}
