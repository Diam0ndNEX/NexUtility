import UIKit
import SwiftUI
import UniformTypeIdentifiers
import NexCore

/// "NexUtility" in the share sheet: copies shared files, images, text and links into the App Group inbox.
/// The app moves them into its Inbox when it opens. If signing dropped the App Group, it says so.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        AppGroup.identifier = Entitlements.discoverAppGroup()
        let host = UIHostingController(rootView: ShareView(model: model) { [weak self] in self?.finish() })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.receive(extensionContext?.inputItems as? [NSExtensionItem] ?? []) }
    }

    private func finish() { extensionContext?.completeRequest(returningItems: nil) }
}

@MainActor
@Observable
final class ShareModel {
    enum State { case working, done(Int), noAppGroup, failed(String) }
    var state: State = .working

    func receive(_ items: [NSExtensionItem]) async {
        guard let inbox = AppGroup.inbox else { state = .noAppGroup; return }
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        if let dir = AppGroup.container, let data = try? NexJSON.encoder.encode(Date()) {
            try? data.write(to: dir.appendingPathComponent("heartbeat-share.json"), options: .atomic)
        }
        var saved = 0
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            do {
                if try await save(provider, to: inbox) { saved += 1 }
            } catch {
                state = .failed(error.localizedDescription)
                return
            }
        }
        state = .done(saved)
    }

    private func save(_ provider: NSItemProvider, to inbox: URL) async throws -> Bool {
        let isFile = [UTType.fileURL, .image, .movie, .audio, .pdf].contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
            || (provider.hasItemConformingToTypeIdentifier(UTType.data.identifier)
                && !provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
                && !provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier))
        if isFile {
            let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .data) == true } ?? UTType.data.identifier
            return try await withCheckedThrowingContinuation { cont in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                    if let url {
                        let name = provider.suggestedName.map { n in
                            (n as NSString).pathExtension.isEmpty ? n + "." + url.pathExtension : n
                        } ?? url.lastPathComponent
                        do {
                            try FileManager.default.copyItem(at: url, to: NexPaths.uniqueURL(in: inbox, fileName: name))
                            cont.resume(returning: true)
                        } catch { cont.resume(throwing: error) }
                    } else {
                        cont.resume(throwing: error ?? JobFailure("Could not read the shared item."))
                    }
                }
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            let item = try await provider.loadItem(forTypeIdentifier: UTType.url.identifier)
            if let url = item as? URL {
                try Data(url.absoluteString.utf8).write(to: NexPaths.uniqueURL(in: inbox, fileName: "Link.txt"))
                return true
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            let item = try await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier)
            if let text = item as? String {
                try Data(text.utf8).write(to: NexPaths.uniqueURL(in: inbox, fileName: "Text.txt"))
                return true
            }
        }
        return false
    }
}

struct ShareView: View {
    let model: ShareModel
    let done: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                switch model.state {
                case .working:
                    ProgressView("Saving to NexUtility…")
                case .done(let n):
                    Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 44)).foregroundStyle(.tint)
                    Text(n == 0 ? "Nothing to save" : "Saved \(n) item\(n == 1 ? "" : "s") to the Inbox").font(.headline)
                    Text("Open NexUtility to use \(n == 1 ? "it" : "them") with any tool.").foregroundStyle(.secondary)
                case .noAppGroup:
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 44)).foregroundStyle(.orange)
                    Text("Sharing isn't available with this signing").font(.headline)
                    Text("The App Group was removed when the app was signed. Use \"Open in NexUtility\" or import from Files instead.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                case .failed(let message):
                    Image(systemName: "xmark.octagon.fill").font(.system(size: 44)).foregroundStyle(.red)
                    Text(message).multilineTextAlignment(.center)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("NexUtility")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) } }
        }
        .preferredColorScheme(.dark)
    }
}
