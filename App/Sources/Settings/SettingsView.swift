import SwiftUI
import NexCore
import NexUI

/// Settings pages. Each is searchable from the Search tab.
enum SettingsPage: String, Hashable, CaseIterable, Identifiable {
    case appearance, formats, behavior, storage, capabilities, diagnostics, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .appearance: "Appearance"
        case .formats: "Units and Formats"
        case .behavior: "Behavior"
        case .storage: "Storage"
        case .capabilities: "Capability Check"
        case .diagnostics: "Diagnostics"
        case .about: "About"
        }
    }
    var symbol: String {
        switch self {
        case .appearance: "paintbrush"
        case .formats: "ruler"
        case .behavior: "hand.tap"
        case .storage: "internaldrive"
        case .capabilities: "checkmark.shield"
        case .diagnostics: "stethoscope"
        case .about: "info.circle"
        }
    }
    var keywords: [String] {
        switch self {
        case .appearance: ["dark", "light", "theme", "mode", "accent", "color", "colour", "system"]
        case .formats: ["metric", "imperial", "units", "24 hour", "time"]
        case .behavior: ["haptics", "vibration", "confirm", "tabs", "recents"]
        case .storage: ["cache", "temp", "inbox", "clean", "space", "history", "clear"]
        case .capabilities: ["signing", "entitlements", "app group", "icloud", "widget", "share", "wifi", "flarestore", "profile"]
        case .diagnostics: ["logs", "debug", "report"]
        case .about: ["version", "build", "source", "flarestore", "github", "update"]
        }
    }

    static var searchItems: [SearchItem] {
        allCases.map { SearchItem(id: "setting.\($0.rawValue)", kind: .setting, title: $0.title, subtitle: "Settings",
                                  symbol: $0.symbol, keywords: $0.keywords) }
    }

    init?(searchID: String) {
        guard searchID.hasPrefix("setting.") else { return nil }
        self.init(rawValue: String(searchID.dropFirst("setting.".count)))
    }
}

struct SettingsView: View {
    @Environment(AppRouter.self) private var router

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.settingsPath) {
            List {
                Section {
                    ForEach([SettingsPage.appearance, .formats, .behavior]) { link($0) }
                }
                Section { link(.storage) }
                Section {
                    link(.capabilities)
                    link(.diagnostics)
                    link(.about)
                } footer: {
                    Text("NexUtility \(AppInfo.versionLine)")
                }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: SettingsPage.self) { page in
                switch page {
                case .appearance: AppearanceSettings()
                case .formats: FormatSettings()
                case .behavior: BehaviorSettings()
                case .storage: StorageSettings()
                case .capabilities: CapabilityCheckView()
                case .diagnostics: DiagnosticsView()
                case .about: AboutView()
                }
            }
        }
    }

    private func link(_ page: SettingsPage) -> some View {
        NavigationLink(value: page) {
            Label { Text(page.title) } icon: { ToolIcon(symbol: page.symbol, tint: .gray, size: 28) }
        }
    }
}

struct AppearanceSettings: View {
    @AppStorage(SettingsKey.appearance) private var appearance = AppearanceMode.dark.rawValue
    @AppStorage(SettingsKey.accent) private var accent = AccentPreset.cyan.rawValue

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Mode", selection: $appearance) {
                    ForEach(AppearanceMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section("Accent Color") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 12) {
                    ForEach(AccentPreset.allCases) { preset in
                        Button { accent = preset.rawValue; Haptics.tap() } label: {
                            Circle().fill(preset.color.gradient)
                                .frame(width: 38, height: 38)
                                .overlay {
                                    if accent == preset.rawValue {
                                        Image(systemName: "checkmark").font(.headline.bold()).foregroundStyle(.white)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preset.title)
                        .accessibilityAddTraits(accent == preset.rawValue ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .navigationTitle("Appearance")
    }
}

struct FormatSettings: View {
    @AppStorage(SettingsKey.units) private var units = UnitSystem.metric.rawValue
    @AppStorage(SettingsKey.use24Hour) private var use24Hour = true

    var body: some View {
        Form {
            Picker("Units", selection: $units) {
                ForEach(UnitSystem.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Toggle("24-Hour Time", isOn: $use24Hour)
        }
        .navigationTitle("Units and Formats")
    }
}

struct BehaviorSettings: View {
    @AppStorage(SettingsKey.haptics) private var haptics = true
    @AppStorage(SettingsKey.confirmDestructive) private var confirm = true
    @AppStorage(SettingsKey.showRecentsOnHome) private var showRecents = true
    @AppStorage("tabCustomization") private var customization = TabViewCustomization()
    @Environment(LibraryStores.self) private var library

    var body: some View {
        Form {
            Toggle("Haptics", isOn: $haptics)
            Toggle("Ask Before Overwriting or Deleting", isOn: $confirm)
            Section("Home") {
                Toggle("Show Recent Tools", isOn: $showRecents)
                Button("Clear Recent Tools") { library.recents.deleteAll() }
            }
            Section {
                Button("Reset Tab Order") { customization = TabViewCustomization() }
            } footer: {
                Text("On iPad, open the sidebar and tap Edit to reorder or hide sections.")
            }
        }
        .navigationTitle("Behavior")
    }
}

struct StorageSettings: View {
    @AppStorage(SettingsKey.inboxAutoCleanDays) private var autoClean = 30
    @Environment(LibraryStores.self) private var library
    @State private var tempSize: Int64 = 0
    @State private var inboxSize: Int64 = 0
    @State private var outputSize: Int64 = 0
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section("Space Used") {
                LabeledContent("Output Folder", value: ByteFormat.string(outputSize))
                LabeledContent("Inbox", value: ByteFormat.string(inboxSize))
                LabeledContent("Temporary Files", value: ByteFormat.string(tempSize))
                Button("Clear Temporary Files") {
                    let tmp = FileManager.default.temporaryDirectory
                    for item in (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? [] {
                        try? FileManager.default.removeItem(at: item)
                    }
                    NexPaths.prepare()
                    measure()
                }
            }
            Section {
                Picker("Auto-Clean Inbox", selection: $autoClean) {
                    Text("Never").tag(0)
                    Text("After 7 Days").tag(7)
                    Text("After 30 Days").tag(30)
                    Text("After 90 Days").tag(90)
                }
            } footer: {
                Text("Results are saved to \"NexUtility Output\", visible in the Files app under On My iPhone › NexUtility.")
            }
            Section {
                Button("Clear History", role: .destructive) { library.history.deleteAll() }
                Button("Reset All Settings", role: .destructive) { confirmReset = true }
            }
        }
        .navigationTitle("Storage")
        .task { measure() }
        .confirmationDialog("Reset all settings to their defaults?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset Settings", role: .destructive) { SettingsKey.resetAll() }
        }
    }

    private func measure() {
        tempSize = FolderSize.of(FileManager.default.temporaryDirectory)
        inboxSize = FolderSize.of(NexPaths.inbox)
        outputSize = FolderSize.of(NexPaths.defaultOutputFolder)
    }
}

enum FolderSize {
    static func of(_ url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in e {
            total += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }
}

struct DiagnosticsView: View {
    @State private var lines: [String] = []

    var body: some View {
        List {
            if !ToolRegistry.shared.problems.isEmpty {
                Section("Tool Registry Problems") {
                    ForEach(ToolRegistry.shared.problems, id: \.self) { Text($0).font(.caption.monospaced()) }
                }
            }
            Section("Tools") {
                ForEach(ToolCategory.allCases) { c in
                    LabeledContent(c.title, value: "\(ToolRegistry.shared.tools(in: c).count)")
                }
            }
            Section("Log") {
                ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element).font(.caption2.monospaced()) }
            }
        }
        .navigationTitle("Diagnostics")
        .toolbar { CopyButton(lines.joined(separator: "\n")) }
        .onAppear { lines = NexLog.recentLines.reversed() }
    }
}

struct AboutView: View {
    static let sourceURL = "https://raw.githubusercontent.com/Diam0ndNEX/NexUtility/source/source.json"
    static let repoURL = URL(string: "https://github.com/Diam0ndNEX/NexUtility")!

    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    Image("AppIconPreview").resizable().frame(width: 88, height: 88)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    Text("NexUtility").font(.title2.bold())
                    Text("Version \(AppInfo.versionLine)").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            Section("Updates") {
                ValueRow("Flarestore source", Self.sourceURL)
                Link(destination: Self.repoURL) { Label("GitHub Repository", systemImage: "link") }
            }
            Section {
                Text("All tools run on this device. NexUtility sends nothing anywhere, except network tools you start yourself and sync you turn on.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("About")
    }
}
