import SwiftUI
import NexCore
import NexUI

@main
struct NexUtilityApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var router = AppRouter()
    @AppStorage(SettingsKey.appearance) private var appearance = AppearanceMode.dark.rawValue
    @AppStorage(SettingsKey.accent) private var accent = AccentPreset.cyan.rawValue
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppBootstrap.run()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(router)
                .environment(LibraryStores.shared)
                .environment(JobRunner.shared)
                .preferredColorScheme((AppearanceMode(rawValue: appearance) ?? .dark).colorScheme)
                .tint((AccentPreset(rawValue: accent) ?? .cyan).color)
                .onOpenURL { router.handle(url: $0) }
        }
        .commands { AppCommands(router: router) }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                if Inbox.collectFromAppGroup() > 0 { router.showInbox() }
                WidgetBridge.refresh()
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        true
    }
}

/// One-time setup at launch.
@MainActor
enum AppBootstrap {
    static func run() {
        SettingsKey.registerDefaults()
        NexPaths.prepare()
        AppGroup.identifier = Entitlements.discoverAppGroup()
        ToolRegistry.shared.register(ToolModules.all)
        JobRunner.shared.history = LibraryStores.shared
        JobRunner.shared.onFinish = { job in
            if case .failed = job.state { Haptics.error() }
        }
        LibraryStores.shared.favorites.onChange = { WidgetBridge.refresh() }
        if UserDefaults.standard.bool(forKey: "NexDemoData") { DemoData.seed() }
        let days = UserDefaults.standard.integer(forKey: SettingsKey.inboxAutoCleanDays)
        Inbox.clean(olderThanDays: days)
        cleanStaleJobFolders()
        NexLog.info("app", "launch \(AppInfo.versionLine), app group: \(AppGroup.identifier ?? "none") (\(AppGroup.container == nil ? "no container" : "container ok")), \(ToolRegistry.shared.all.count) tools")
    }

    /// Job workspaces left behind by a crash.
    private static func cleanStaleJobFolders() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: NexPaths.jobsTemp, includingPropertiesForKeys: nil) else { return }
        for item in items { try? fm.removeItem(at: item) }
    }
}

/// Writes the favorites the widget shows (only when the App Group works after signing).
@MainActor
enum WidgetBridge {
    static func refresh() {
        guard AppGroup.container != nil else { return }
        let items = LibraryStores.shared.favoriteIDs.compactMap { ToolRegistry.shared.tool(id: $0)?.info }
            .map { WidgetSnapshot.Item(id: $0.id, title: $0.title, symbol: $0.symbol) }
        WidgetSnapshot(favorites: items).write()
    }
}

/// Sample favorites, history and files for the UI tour screenshots (launch argument -NexDemoData YES).
@MainActor
enum DemoData {
    static func seed() {
        let lib = LibraryStores.shared
        for id in ToolRegistry.shared.all.prefix(6).map(\.id) where !lib.isFavorite(id) { lib.toggleFavorite(id) }
        for id in ToolRegistry.shared.all.prefix(4).map(\.id) { lib.noteOpened(id) }
        if lib.history.records.isEmpty, let tool = ToolRegistry.shared.all.first {
            let now = Date()
            lib.history.upsert(HistoryRecord(toolID: tool.id, title: "Holiday photos.zip", summary: "Hashed 1 file",
                                             status: .succeeded, startedAt: now.addingTimeInterval(-600), duration: 2.4))
            lib.history.upsert(HistoryRecord(toolID: tool.id, title: "3 files", summary: "Cancelled",
                                             status: .cancelled, startedAt: now.addingTimeInterval(-90_000), duration: 1))
            lib.history.upsert(HistoryRecord(toolID: tool.id, title: "backup.iso", summary: "The file could not be read.",
                                             status: .failed, startedAt: now.addingTimeInterval(-200_000), duration: 0.2))
        }
        let sample = NexPaths.documents.appendingPathComponent("Sample")
        if !FileManager.default.fileExists(atPath: sample.path) {
            try? FileManager.default.createDirectory(at: sample, withIntermediateDirectories: true)
            try? Data("Hello from NexUtility".utf8).write(to: sample.appendingPathComponent("Notes.txt"))
            try? Data(repeating: 7, count: 2_400_000).write(to: NexPaths.documents.appendingPathComponent("Archive.zip"))
            _ = try? Inbox.add(text: "Shared from Safari", name: "Clipboard")
        }
    }
}
