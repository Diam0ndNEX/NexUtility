import SwiftUI
import NexCore
import NexUI

/// Developer › Link Cleaner.
public enum LinkCleanerTool {
    public static let id = "developer.link-cleaner"
    public static let info = ToolInfo(
        id: id, title: "Link Cleaner",
        subtitle: "Strip tracking (utm, fbclid, gclid, si and 100+ more), unwrap redirects and AMP, expand short links",
        symbol: "sparkles", category: .developer,
        keywords: ["clean url", "tracking", "utm", "fbclid", "gclid", "privacy", "amp", "short link", "expand", "unshorten", "redirect", "share link"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { LinkCleanerView() } }
}

struct LinkCleanerView: View {
    @State private var input = DemoMode.isActive
        ? "Look at this: https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=AbCdEf123&feature=share and https://example.com/shop?id=7&utm_source=newsletter&utm_medium=email&fbclid=IwAR0xyz"
        : ""
    @State private var expanded: [String: String] = [:]
    @State private var expanding = false
    @State private var expandError: String?
    @AppStorage("dev.links.autoPaste") private var autoPaste = false

    var body: some View {
        let cleanedAll = LinkCleaner.cleanAll(in: input)
        let results = cleanedAll.1
        let final = applyExpanded(cleanedAll.0)
        ToolScreen {
            TextInputEditor(text: $input, placeholder: "Paste one or more links, or text with links", monospaced: false, minHeight: 110)
        } options: {
            Toggle("Paste from the clipboard when opened", isOn: $autoPaste)
            Button {
                Task { await expandAll(results.map(\.cleaned)) }
            } label: { Label(expanding ? "Expanding…" : "Expand Short Links", systemImage: "arrow.up.right.square") }
                .disabled(results.isEmpty || expanding)
            Text("Expanding contacts each link's server to follow its redirects. Cleaning itself never uses the network.")
                .font(.caption).foregroundStyle(.secondary)
        } result: {
            if input.isEmpty { HintText("Paste a link. Tracking parts are removed as you type.") }
            else if results.isEmpty { HintText("No links found in this text.") }
            else {
                OutputTextView(text: final, monospaced: false, fileName: "Links.txt")
                if let expandError { ErrorText(expandError) }
                let total = results.reduce(0) { $0 + $1.removed.count }
                Label(total == 0 ? "These links have no tracking I know of." : "Removed \(total) tracking part\(total == 1 ? "" : "s")",
                      systemImage: total == 0 ? "checkmark.circle" : "sparkles")
                    .foregroundStyle(total == 0 ? Color.secondary : Color.green).font(.callout)
                ForEach(Array(results.enumerated()), id: \.offset) { _, r in
                    if !r.removed.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.cleaned).font(.caption.monospaced()).lineLimit(2)
                            Text("Removed: " + r.removed.joined(separator: ", ")).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .onAppear {
            if autoPaste, input.isEmpty, let s = Clipboard.string, s.contains("http") { input = s }
        }
    }

    private func applyExpanded(_ text: String) -> String {
        var t = text
        for (short, long) in expanded { t = t.replacingOccurrences(of: short, with: LinkCleaner.clean(long).cleaned) }
        return t
    }

    private func expandAll(_ links: [String]) async {
        expanding = true; expandError = nil
        defer { expanding = false }
        var failures = 0
        for l in links {
            do { expanded[l] = try await LinkCleaner.expand(l) } catch { failures += 1 }
        }
        if failures > 0 { expandError = "\(failures) link\(failures == 1 ? "" : "s") couldn't be reached." }
    }
}
