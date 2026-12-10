import SwiftUI
import UniformTypeIdentifiers
import NexCore
#if canImport(UIKit)
import UIKit
#endif

/// Picks files from Files (iCloud Drive, On My iPhone, USB drives). Access the URLs inside
/// `url.startAccessingSecurityScopedResource()` / `stop...` or use `SecurityScoped.access`.
public struct FilePickerButton: View {
    let title: String
    let types: [UTType]
    let multiple: Bool
    let onPick: ([URL]) -> Void
    @State private var showing = false

    public init(_ title: String = "Choose Files", types: [UTType] = [.item], multiple: Bool = true, onPick: @escaping ([URL]) -> Void) {
        self.title = title; self.types = types; self.multiple = multiple; self.onPick = onPick
    }

    public var body: some View {
        Button { showing = true } label: { Label(title, systemImage: "folder") }
            .keyboardShortcut("o", modifiers: .command)
            .fileImporter(isPresented: $showing, allowedContentTypes: types, allowsMultipleSelection: multiple) { result in
                if case .success(let urls) = result { onPick(urls) }
            }
    }
}

/// Accepts files dropped from Files, Photos or another app (iPad drag and drop).
public struct FileDropModifier: ViewModifier {
    let onDrop: ([URL]) -> Void
    @State private var targeted = false

    public func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(.tint, style: StrokeStyle(lineWidth: 3, dash: [8]))
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                onDrop(urls); return !urls.isEmpty
            } isTargeted: { targeted = $0 }
    }
}

public extension View {
    func acceptsFileDrops(_ onDrop: @escaping ([URL]) -> Void) -> some View { modifier(FileDropModifier(onDrop: onDrop)) }
}

/// Copy text with a short confirmation.
public struct CopyButton: View {
    let text: String
    let title: String
    @State private var copied = false
    public init(_ text: String, title: String = "Copy") { self.text = text; self.title = title }
    public var body: some View {
        Button {
            Clipboard.copy(text)
            Haptics.success()
            copied = true
            Task { try? await Task.sleep(nanoseconds: 1_200_000_000); copied = false }
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .disabled(text.isEmpty)
    }
}

public enum Clipboard {
    public static func copy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }
    public static var string: String? {
        #if canImport(UIKit)
        UIPasteboard.general.string
        #else
        nil
        #endif
    }
}

public enum Haptics {
    public static var enabled: Bool { UserDefaults.standard.object(forKey: SettingsKey.haptics) as? Bool ?? true }
    @MainActor public static func success() {
        #if canImport(UIKit)
        guard enabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }
    @MainActor public static func error() {
        #if canImport(UIKit)
        guard enabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }
    @MainActor public static func tap() {
        #if canImport(UIKit)
        guard enabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
}

/// A row that shows a label and a selectable value (monospaced) with a copy button.
public struct ValueRow: View {
    let label: String
    let value: String
    public init(_ label: String, _ value: String) { self.label = label; self.value = value }
    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                CopyButton(value).labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            Text(value).font(.callout.monospaced()).textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}

/// Error banner for a tool's result area.
public struct ErrorText: View {
    let message: String
    public init(_ message: String) { self.message = message }
    public var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.red)
            .font(.callout)
    }
}

/// Share / Save to Files / Quick Look for result files.
public struct ResultFilesView: View {
    let urls: [URL]
    public init(_ urls: [URL]) { self.urls = urls }
    public var body: some View {
        ForEach(urls, id: \.self) { url in
            HStack {
                Image(systemName: "doc")
                VStack(alignment: .leading) {
                    Text(url.lastPathComponent).lineLimit(1)
                    Text(NexPaths.displayPath(url.deletingLastPathComponent())).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
            }
        }
        if urls.count > 1 {
            ShareLink(items: urls) { Label("Share All", systemImage: "square.and.arrow.up.on.square") }
        }
    }
}

#if canImport(UIKit)
/// Picks a folder (iCloud Drive, On My iPhone, USB drives) with UIKit's document picker presented from the
/// top view controller. SwiftUI's `.fileImporter(allowedContentTypes: [.folder])` can leave the picker's
/// Open button doing nothing on iOS 27 (seen in Capability Check), so every folder pick goes through here.
/// The URL is security scoped: use `SecurityScoped.access` and keep a bookmark to reopen it later.
@MainActor
public enum FolderPicker {
    private static var active: Coordinator?

    public static func present(onPick: @escaping (URL) -> Void) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        let coordinator = Coordinator(onPick: onPick)
        active = coordinator
        picker.delegate = coordinator
        guard let top = topViewController() else { active = nil; return }
        top.present(picker, animated: true)
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPick(url) }
            FolderPicker.active = nil
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            FolderPicker.active = nil
        }
    }
}

/// A button that opens `FolderPicker`.
public struct FolderPickerButton: View {
    let title: String
    let onPick: (URL) -> Void

    public init(_ title: String = "Choose Folder…", onPick: @escaping (URL) -> Void) {
        self.title = title; self.onPick = onPick
    }

    public var body: some View {
        Button { FolderPicker.present(onPick: onPick) } label: { Label(title, systemImage: "folder.badge.plus") }
    }
}
#endif
