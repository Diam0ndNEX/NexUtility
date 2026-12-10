import SwiftUI
import NexCore
import NexUI
import NexArchive

struct ToolRoute: Hashable { let id: String }

struct RootView: View {
    @Environment(AppRouter.self) private var router
    @AppStorage("tabCustomization") private var customization = TabViewCustomization()

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            Tab(AppTab.home.title, systemImage: AppTab.home.symbol, value: AppTab.home) { HomeView() }
                .customizationID("tab.home")
            Tab(AppTab.tools.title, systemImage: AppTab.tools.symbol, value: AppTab.tools) { ToolsView() }
                .customizationID("tab.tools")
            Tab(AppTab.files.title, systemImage: AppTab.files.symbol, value: AppTab.files) {
                NavigationStack { FilesBrowserView() }
            }
            .customizationID("tab.files")
            Tab(AppTab.settings.title, systemImage: AppTab.settings.symbol, value: AppTab.settings) { SettingsView() }
                .customizationID("tab.settings")
            Tab(value: AppTab.search, role: .search) { SearchView() }
                .customizationID("tab.search")
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabViewCustomization($customization)
        .sheet(isPresented: $router.showingInbox) { InboxView() }
        .onReceive(NotificationCenter.default.publisher(for: .nexOpenTool)) { note in
            if let id = note.object as? String { router.open(toolID: id) }
        }
        .overlay(alignment: .bottom) { JobBanner() }
        .overlay(alignment: .topLeading) {
            if UserDefaults.standard.bool(forKey: "NexTour") {
                // The tour advances itself; UITests/UITour.swift waits for the label to change and screenshots.
                Text(router.tourStepName.isEmpty ? "start" : router.tourStepName)
                    .font(.system(size: 2))
                    .accessibilityIdentifier("nex-tour-step")
                    .frame(width: 12, height: 4)
                    .opacity(0.05)
                    .allowsHitTesting(false)
                    .task {
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        while router.tourStepName != "end" {
                            router.advanceTour()
                            try? await Task.sleep(nanoseconds: 2_600_000_000)
                        }
                    }
            }
        }
    }
}

extension TabViewCustomization: @retroactive RawRepresentable {
    public init?(rawValue: String) {
        guard let data = rawValue.data(using: .utf8),
              let value = try? JSONDecoder().decode(TabViewCustomization.self, from: data) else { return nil }
        self = value
    }

    public var rawValue: String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Opens a tool with the shared toolbar (favorite, history) and records it in Recents.
struct ToolHostView: View {
    let toolID: String
    @Environment(LibraryStores.self) private var library
    @State private var showHistory = false

    var body: some View {
        if let tool = ToolRegistry.shared.tool(id: toolID) {
            tool.makeView()
                .navigationTitle(tool.info.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button { showHistory = true } label: { Label("History", systemImage: "clock") }
                        Button {
                            library.toggleFavorite(toolID)
                            Haptics.tap()
                        } label: {
                            Label(library.isFavorite(toolID) ? "Unfavorite" : "Favorite",
                                  systemImage: library.isFavorite(toolID) ? "star.fill" : "star")
                        }
                        .keyboardShortcut("d", modifiers: .command)
                    }
                }
                .sheet(isPresented: $showHistory) {
                    NavigationStack {
                        HistoryList(toolID: toolID)
                            .navigationTitle("\(tool.info.title) History")
                            .navigationDestination(for: ToolRoute.self) { ToolHostView(toolID: $0.id) }
                    }
                        .presentationDetents([.medium, .large])
                }
                .onAppear { library.noteOpened(toolID) }
                .id(toolID)
        } else {
            ContentUnavailableView("Tool not found", systemImage: "questionmark.square.dashed",
                                   description: Text("This tool isn't in this version of NexUtility."))
        }
    }
}

/// Thin progress bar for running jobs, shown above the tab bar from any screen.
struct JobBanner: View {
    @Environment(JobRunner.self) private var runner

    var body: some View {
        if let job = runner.activeJobs.first {
            HStack(spacing: 12) {
                ProgressView(value: job.progress.fraction ?? 0)
                    .frame(maxWidth: 120)
                VStack(alignment: .leading, spacing: 0) {
                    Text(job.title).font(.caption.weight(.semibold)).lineLimit(1)
                    Text(job.progress.message.isEmpty ? "Working…" : job.progress.message)
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if runner.activeJobs.count > 1 { Text("+\(runner.activeJobs.count - 1)").font(.caption2) }
                Button { job.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                    .accessibilityLabel("Cancel \(job.title)")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .glassEffect(in: .capsule)
            .padding(.horizontal)
            .padding(.bottom, 64)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// Keyboard shortcuts and the iPad menu bar.
struct AppCommands: Commands {
    let router: AppRouter

    var body: some Commands {
        CommandMenu("Go") {
            Button("Home") { router.tab = .home }.keyboardShortcut("1", modifiers: .command)
            Button("Tools") { router.tab = .tools }.keyboardShortcut("2", modifiers: .command)
            Button("Files") { router.tab = .files }.keyboardShortcut("3", modifiers: .command)
            Button("Settings") { router.tab = .settings }.keyboardShortcut("4", modifiers: .command)
            Button("History") { router.showHistory() }.keyboardShortcut("y", modifiers: .command)
            Button("Search") { router.tab = .search }.keyboardShortcut("f", modifiers: .command)
            Button("Inbox") { router.showInbox() }.keyboardShortcut("i", modifiers: [.command, .shift])
            Divider()
            ForEach(Array(ToolCategory.allCases.enumerated()), id: \.element) { index, category in
                Button(category.title) { router.open(category: category) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { router.tab = .settings }.keyboardShortcut(",", modifiers: .command)
        }
    }
}
