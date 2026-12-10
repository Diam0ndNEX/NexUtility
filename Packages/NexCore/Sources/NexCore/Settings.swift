import Foundation

/// Light, Dark or Follow System. Dark is the default (Marvi's choice) and the main design target.
public enum AppearanceMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case dark, light, system
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .dark: "Dark"
        case .light: "Light"
        case .system: "Follow System"
        }
    }
}

/// Accent colour presets (Settings > Appearance). Hex so the widget and the web server can use them too.
public enum AccentPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case cyan, blue, violet, pink, orange, green, mono
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var hex: String {
        switch self {
        case .cyan: "#22D3EE"
        case .blue: "#3B82F6"
        case .violet: "#8B5CF6"
        case .pink: "#EC4899"
        case .orange: "#F59E0B"
        case .green: "#22C55E"
        case .mono: "#A1A1AA"
        }
    }
}

public enum UnitSystem: String, CaseIterable, Codable, Sendable, Identifiable {
    case metric, imperial
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// UserDefaults keys. Every new key goes here with its default in `SettingsKey.defaults`,
/// so Reset and sync know about it. Use with @AppStorage(SettingsKey.x).
public enum SettingsKey {
    public static let appearance = "appearance"                 // AppearanceMode raw value
    public static let accent = "accent"                         // AccentPreset raw value
    public static let units = "units"                           // UnitSystem raw value
    public static let use24Hour = "use24Hour"                   // Bool
    public static let haptics = "haptics"                       // Bool
    public static let confirmDestructive = "confirmDestructive" // Bool
    public static let tabOrder = "tabOrder"                     // comma-separated tab ids
    public static let hiddenTabs = "hiddenTabs"                 // comma-separated tab ids
    public static let inboxAutoCleanDays = "inboxAutoCleanDays" // Int, 0 = never
    public static let outputFolderBookmark = "outputFolderBookmark" // Data (security-scoped bookmark)
    public static let showRecentsOnHome = "showRecentsOnHome"   // Bool

    public static let defaults: [String: Any] = [
        appearance: AppearanceMode.dark.rawValue,
        accent: AccentPreset.cyan.rawValue,
        units: UnitSystem.metric.rawValue,
        use24Hour: true,
        haptics: true,
        confirmDestructive: true,
        tabOrder: "",
        hiddenTabs: "",
        inboxAutoCleanDays: 30,
        showRecentsOnHome: true,
    ]

    public static func registerDefaults(_ defaults: UserDefaults = .standard) {
        defaults.register(defaults: Self.defaults)
    }

    /// Puts every key back to its default.
    public static func resetAll(_ defaults: UserDefaults = .standard) {
        for key in Self.defaults.keys { defaults.removeObject(forKey: key) }
        defaults.removeObject(forKey: outputFolderBookmark)
    }
}
