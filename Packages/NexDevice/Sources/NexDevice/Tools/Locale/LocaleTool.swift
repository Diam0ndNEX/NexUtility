import SwiftUI
import UIKit
import NexCore
import NexUI

/// Device › Locale and Region.
public enum LocaleTool {
    public static let id = "device.locale"
    public static let info = ToolInfo(
        id: id, title: "Locale and Region",
        subtitle: "Language, region, calendar, number, date and currency formats, time zone and keyboards",
        symbol: "globe", category: .device,
        keywords: ["locale", "region", "language", "calendar", "time zone", "timezone", "date format", "number format",
                   "currency", "measurement", "metric", "keyboard languages", "first weekday", "24 hour"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { LocaleView() } }
}

public enum LocaleReport {
    public static func sections(locale: Locale = .current, timeZone: TimeZone = .current, now: Date = Date()) -> [InfoSection] {
        let en = Locale(identifier: "en")
        func name(_ code: String?, _ f: (Locale, String) -> String?) -> String {
            guard let code else { return "Not set" }
            return f(en, code) ?? code
        }
        var lang = [InfoRow("Locale", locale.identifier),
                    InfoRow("Language", name(locale.language.languageCode?.identifier) { $0.localizedString(forLanguageCode: $1) }),
                    InfoRow("Region", name(locale.region?.identifier) { $0.localizedString(forRegionCode: $1) })]
        lang.append(InfoRow("Preferred languages", Locale.preferredLanguages.prefix(6).joined(separator: ", ")))
        if let script = locale.language.script?.identifier { lang.append(InfoRow("Script", script)) }

        var formats: [InfoRow] = []
        formats.append(InfoRow("Date", now.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(locale))))
        formats.append(InfoRow("Short date", now.formatted(Date.FormatStyle(date: .numeric, time: .omitted).locale(locale))))
        formats.append(InfoRow("Time", now.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))))
        let hourCycle = locale.hourCycle
        formats.append(InfoRow("Clock", hourCycle == .zeroToTwentyThree || hourCycle == .oneToTwentyFour ? "24-hour" : "12-hour"))
        formats.append(InfoRow("Number", (1234567.891).formatted(.number.locale(locale))))
        formats.append(InfoRow("Decimal separator", locale.decimalSeparator ?? "."))
        formats.append(InfoRow("Grouping separator", (locale.groupingSeparator ?? ",").replacingOccurrences(of: "\u{00A0}", with: "(space)").replacingOccurrences(of: "\u{202F}", with: "(thin space)")))
        if let currency = locale.currency?.identifier {
            formats.append(InfoRow("Currency", "\(currency) \(locale.currencySymbol ?? "")"))
            formats.append(InfoRow("Money", (1234.5).formatted(.currency(code: currency).locale(locale))))
        }
        formats.append(InfoRow("Percent", (0.256).formatted(.percent.locale(locale))))

        var measure: [InfoRow] = []
        let system: String = switch locale.measurementSystem {
        case .metric: "Metric"
        case .us: "US"
        case .uk: "UK"
        default: locale.measurementSystem.identifier
        }
        measure.append(InfoRow("Measurement system", system))
        measure.append(InfoRow("Temperature", Measurement(value: 21, unit: UnitTemperature.celsius).formatted(.measurement(width: .abbreviated, usage: .weather).locale(locale))))
        let cal = locale.calendar
        measure.append(InfoRow("Calendar", "\(cal.identifier)".capitalized))
        let weekday = cal.weekdaySymbols[(cal.firstWeekday - 1 + 7) % 7]
        measure.append(InfoRow("First day of week", weekday))
        measure.append(InfoRow("Week of year", "\(cal.component(.weekOfYear, from: now))"))

        let offset = timeZone.secondsFromGMT(for: now)
        let sign = offset >= 0 ? "+" : "−"
        let tz = [InfoRow("Time zone", timeZone.identifier),
                  InfoRow("Name", timeZone.localizedName(for: timeZone.isDaylightSavingTime(for: now) ? .daylightSaving : .standard, locale: en) ?? timeZone.identifier),
                  InfoRow("UTC offset", String(format: "UTC%@%02d:%02d", sign, abs(offset) / 3600, (abs(offset) % 3600) / 60)),
                  InfoRow("Daylight saving", timeZone.isDaylightSavingTime(for: now) ? "Now in effect" : "Not in effect"),
                  InfoRow("Next change", timeZone.nextDaylightSavingTimeTransition(after: now)?.formatted(date: .abbreviated, time: .shortened) ?? "None")]
        return [InfoSection("Language", lang), InfoSection("Formats", formats), InfoSection("Measurement and calendar", measure),
                InfoSection("Time zone", tz)]
    }
}

struct LocaleView: View {
    @State private var sections: [InfoSection] = []
    @State private var keyboards: [String] = []

    var body: some View {
        DevicePage {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)], spacing: 16) {
                ForEach(sections) { s in
                    DeviceCard(s.title) { ForEach(s.rows) { InfoLine($0.label, $0.value) } }
                }
                DeviceCard("Keyboards") {
                    if keyboards.isEmpty { Text("No keyboard languages reported.").foregroundStyle(.secondary) }
                    ForEach(keyboards, id: \.self) { Text($0) }
                    Text("Languages of the keyboards iOS has active. Third-party keyboards show up only while in use.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: InfoText.render(sections)) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
        .onAppear { load() }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in load() }
    }

    private func load() {
        sections = LocaleReport.sections()
        let en = Locale(identifier: "en")
        keyboards = Array(Set(UITextInputMode.activeInputModes.compactMap(\.primaryLanguage)))
            .sorted()
            .map { code in
                if code == "emoji" { return "Emoji" }
                if code == "dictation" { return "Dictation" }
                return en.localizedString(forIdentifier: code).map { "\($0) (\(code))" } ?? code
            }
    }
}
