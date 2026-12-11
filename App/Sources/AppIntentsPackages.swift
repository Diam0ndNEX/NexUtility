import AppIntents
import NexDocs
import NexArchive
import NexMedia
import NexNet
import NexDev
import NexEveryday
import NexDevice

/// Shortcuts: every feature package's App Intents, one line per package (already complete).
/// App Shortcuts phrases: add `AppShortcut`s to NexUtilityShortcuts below (only one provider is allowed per app).
struct NexUtilityIntents: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] {
        [
            NexDocsIntentsPackage.self,
            NexArchiveIntentsPackage.self,
            NexMediaIntentsPackage.self,
            NexNetIntentsPackage.self,
            NexDevIntentsPackage.self,
            NexEverydayIntentsPackage.self,
            NexDeviceIntentsPackage.self,
        ]
    }
}

/// Opens a tool by name, so Shortcuts and Siri can always reach every tool even before it has its own actions.
struct OpenToolIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Tool"
    static let description = IntentDescription("Opens a NexUtility tool.")
    static let openAppWhenRun = true

    @Parameter(title: "Tool ID", description: "For example documents.hash")
    var toolID: String

    @MainActor
    func perform() async throws -> some IntentResult {
        AppIntentRouter.pendingToolID = toolID
        return .result()
    }
}

/// Hands intents' navigation to the window's router.
@MainActor
enum AppIntentRouter {
    static var pendingToolID: String? {
        didSet { if let id = pendingToolID { NotificationCenter.default.post(name: .nexOpenTool, object: id) } }
    }
}

extension Notification.Name {
    static let nexOpenTool = Notification.Name("NexUtilityOpenTool")
}

/// App Shortcuts: ready-made Siri and Spotlight phrases (the only AppShortcutsProvider in the app).
struct NexUtilityShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: MergePDFsIntent(),
                    phrases: ["Merge PDFs with \(.applicationName)", "Combine PDFs in \(.applicationName)"],
                    shortTitle: "Merge PDFs", systemImageName: "doc.on.doc")
        AppShortcut(intent: CompressPDFIntent(),
                    phrases: ["Compress a PDF with \(.applicationName)", "Shrink a PDF in \(.applicationName)"],
                    shortTitle: "Compress PDF", systemImageName: "arrow.down.doc")
        AppShortcut(intent: ImagesToPDFIntent(),
                    phrases: ["Make a PDF from images with \(.applicationName)", "Images to PDF in \(.applicationName)"],
                    shortTitle: "Images to PDF", systemImageName: "photo.on.rectangle")
        AppShortcut(intent: OCRToTextIntent(),
                    phrases: ["Recognize text with \(.applicationName)", "Scan text in \(.applicationName)"],
                    shortTitle: "Recognize Text", systemImageName: "text.viewfinder")
    }
}
