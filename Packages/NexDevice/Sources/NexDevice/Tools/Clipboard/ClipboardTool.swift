import SwiftUI
import UIKit
import UniformTypeIdentifiers
import NexCore
import NexUI

/// Device › Clipboard (viewer and history).
public enum ClipboardTool {
    public static let id = "device.clipboard"
    public static let info = ToolInfo(
        id: id, title: "Clipboard History",
        subtitle: "See what's on the clipboard, save it to a searchable history, pin and copy back",
        symbol: "list.clipboard", category: .device,
        keywords: ["clipboard", "pasteboard", "copy", "paste", "history", "clips", "snippets", "pinned"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ClipboardView() } }
}

struct ClipboardView: View {
    @State private var store = ClipboardStore.shared
    @State private var query = ""
    @State private var changeCount = UIPasteboard.general.changeCount
    @State private var savedChangeCount = -1
    @State private var summary = ""
    @State private var confirmClear = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Label(summary.isEmpty ? "Checking the clipboard…" : summary, systemImage: "doc.on.clipboard")
                        .font(.subheadline.weight(.medium))
                    if changeCount != savedChangeCount && UIPasteboard.general.numberOfItems > 0 {
                        Text("New content since you last saved. Tap Paste to keep it.").font(.caption).foregroundStyle(.orange)
                    }
                    PasteButton(supportedContentTypes: [.image, .url, .plainText, .text]) { providers in
                        Task { await receive(providers) }
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonBorderShape(.capsule)
                    Text("iOS asks before any app reads the clipboard; the Paste button is the one way that never shows that prompt. NexUtility keeps the history on this device only.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } header: { Text("Clipboard now") }

            Section {
                if store.items.isEmpty {
                    Text(DemoMode.isActive ? "" : "Nothing saved yet.").foregroundStyle(.secondary)
                }
                ForEach(store.search(query)) { item in
                    row(item)
                        .swipeActions(edge: .trailing) {
                            Button("Delete", systemImage: "trash", role: .destructive) { store.delete(item) }
                        }
                        .swipeActions(edge: .leading) {
                            Button(item.pinned ? "Unpin" : "Pin", systemImage: item.pinned ? "pin.slash" : "pin") { store.togglePin(item) }
                                .tint(.orange)
                        }
                        .contextMenu {
                            Button("Copy", systemImage: "doc.on.doc") { copy(item) }
                            Button(item.pinned ? "Unpin" : "Pin", systemImage: "pin") { store.togglePin(item) }
                            if item.kind != .image { ShareLink(item: item.text) }
                            Button("Delete", systemImage: "trash", role: .destructive) { store.delete(item) }
                        }
                }
            } header: {
                HStack {
                    Text("History (\(store.items.count))")
                    Spacer()
                    if !store.items.isEmpty {
                        Button("Clear", role: .destructive) { confirmClear = true }.font(.caption)
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search history")
        .confirmationDialog("Clear the history? Pinned items stay.", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { store.clearUnpinned() }
        }
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in Task { await refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in Task { await refresh() } }
        .onAppear {
            if DemoMode.isActive && store.items.isEmpty {
                store.add(text: "https://github.com/Diam0ndNEX/NexUtility")
                store.add(text: "Meeting moved to 15:30, room B")
            }
        }
    }

    private func row(_ item: ClipItem) -> some View {
        Button { copy(item) } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: item.kind == .image ? "photo" : (item.kind == .link ? "link" : "text.alignleft"))
                    .foregroundStyle(ToolCategory.device.tint)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 4) {
                    if item.kind == .image, let url = store.imageURL(item), let img = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: 120).clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        Text(item.text).lineLimit(4).font(.callout)
                    }
                    HStack(spacing: 6) {
                        if item.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange) }
                        Text(item.date.formatted(.relative(presentation: .named)))
                        if item.kind != .image { Text("· \(item.text.count) characters") }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Copies to the clipboard")
    }

    private func copy(_ item: ClipItem) {
        if item.kind == .image, let url = store.imageURL(item), let img = UIImage(contentsOfFile: url.path) {
            UIPasteboard.general.image = img
        } else {
            UIPasteboard.general.string = item.text
        }
        savedChangeCount = UIPasteboard.general.changeCount
        Haptics.success()
    }

    /// Describes the clipboard without reading it (no paste prompt).
    private func refresh() async {
        let pb = UIPasteboard.general
        changeCount = pb.changeCount
        guard pb.numberOfItems > 0 else { summary = "The clipboard is empty."; return }
        var kinds: [String] = []
        if pb.hasURLs { kinds.append("a link") }
        if pb.hasStrings && !pb.hasURLs { kinds.append("text") }
        if pb.hasImages { kinds.append("an image") }
        if pb.hasColors { kinds.append("a color") }
        if kinds.isEmpty { kinds.append("data") }
        summary = "The clipboard holds \(kinds.joined(separator: " and "))" + (pb.numberOfItems > 1 ? " (\(pb.numberOfItems) items)." : ".")
    }

    private func receive(_ providers: [NSItemProvider]) async {
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.image.identifier),
               let data = await Self.loadData(p, .image),
               let img = UIImage(data: data), let png = img.pngData() {
                store.add(imagePNG: png)
            } else if p.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                      let url = await Self.load(p, URL.self) {
                store.add(text: url.absoluteString)
            } else if let text = await Self.load(p, String.self) {
                store.add(text: text)
            }
        }
        savedChangeCount = UIPasteboard.general.changeCount
        Haptics.success()
    }

    static func loadData(_ p: NSItemProvider, _ type: UTType) async -> Data? {
        await withCheckedContinuation { cont in
            _ = p.loadDataRepresentation(for: type) { data, _ in cont.resume(returning: data) }
        }
    }

    static func load<T: Transferable & Sendable>(_ p: NSItemProvider, _ type: T.Type) async -> T? {
        await withCheckedContinuation { cont in
            _ = p.loadTransferable(type: type) { result in cont.resume(returning: try? result.get()) }
        }
    }
}
