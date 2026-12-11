import SwiftUI
import NexCore
import NexUI

/// Developer › Redact Text.
public enum RedactTool {
    public static let id = "developer.redact-text"
    public static let info = ToolInfo(
        id: id, title: "Redact Text",
        subtitle: "Mask emails, phone numbers, IBANs, card numbers, names and addresses before you share text",
        symbol: "eye.slash", category: .developer,
        keywords: ["redact", "mask", "anonymize", "privacy", "censor", "hide", "personal data", "pii", "gdpr", "email", "phone", "iban", "credit card"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { RedactView() } }

    static let sample = """
    Hi Anna Berger, please send the invoice to anna.berger@example.com or call +43 660 1234567.
    Pay to AT61 1904 3002 3457 3201, card 4111 1111 1111 1111. Office: Stephansplatz 1, 1010 Wien.
    """
}

struct RedactView: View {
    @State private var input = DemoMode.isActive ? RedactTool.sample : ""
    @State private var kinds: Set<SensitiveKind> = TextRedactor.defaultKinds
    @AppStorage("dev.redact.style") private var style: MaskStyle = .blocks
    @State private var matches: [SensitiveMatch] = []
    @State private var skipped: Set<String> = []
    @State private var custom = ""

    var body: some View {
        ToolScreen {
            TextInputEditor(text: $input, placeholder: "Text to redact", monospaced: false, minHeight: 140)
        } options: {
            Picker("Mask", selection: $style) { ForEach(MaskStyle.allCases) { Text($0.title).tag($0) } }
            ForEach(SensitiveKind.allCases) { k in
                Toggle(k.title, isOn: Binding(get: { kinds.contains(k) }, set: { if $0 { kinds.insert(k) } else { kinds.remove(k) } }))
            }
            TextField("Also hide these words (comma separated)", text: $custom).autocorrectionDisabled()
            Text("Names use on-device language analysis and can miss some. Check the result before sharing.")
                .font(.caption).foregroundStyle(.secondary)
        } result: {
            if input.isEmpty { HintText("Paste text. Found items are masked as you type; tap one to keep it.") }
            else {
                OutputTextView(text: output, monospaced: false, fileName: "Redacted.txt")
                if !allMatches.isEmpty {
                    Text("Found \(allMatches.count) item\(allMatches.count == 1 ? "" : "s")").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(allMatches) { m in
                        Button {
                            if skipped.contains(m.id) { skipped.remove(m.id) } else { skipped.insert(m.id) }
                        } label: {
                            HStack {
                                Image(systemName: skipped.contains(m.id) ? "eye" : "eye.slash.fill")
                                    .foregroundStyle(skipped.contains(m.id) ? Color.secondary : Color.accentColor)
                                Text(m.kind.label).font(.caption.monospaced()).foregroundStyle(.secondary)
                                Text(m.text).lineLimit(1).strikethrough(!skipped.contains(m.id))
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(skipped.contains(m.id) ? "Kept visible. Tap to hide." : "Hidden. Tap to keep visible.")
                    }
                } else {
                    Label("Nothing sensitive found with these options.", systemImage: "checkmark.shield").foregroundStyle(.green)
                }
            }
        }
        .task(id: TaskKey(input: input, kinds: kinds)) {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled { return }
            let t = input, k = kinds
            matches = await Task.detached(priority: .userInitiated) { TextRedactor.find(in: t, kinds: k) }.value
            skipped = []
        }
    }

    struct TaskKey: Equatable { var input: String; var kinds: Set<SensitiveKind> }

    private var allMatches: [SensitiveMatch] {
        var all = matches
        let ns = input as NSString
        for word in custom.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !word.isEmpty {
            var r = ns.range(of: word, options: .caseInsensitive)
            while r.location != NSNotFound {
                if !all.contains(where: { NSIntersectionRange($0.range, r).length > 0 }) {
                    all.append(SensitiveMatch(kind: .name, range: r, text: ns.substring(with: r)))
                }
                let next = r.location + r.length
                r = ns.range(of: word, options: .caseInsensitive, range: NSRange(location: next, length: ns.length - next))
            }
        }
        return all.sorted { $0.range.location < $1.range.location }
    }

    private var output: String {
        TextRedactor.redact(input, matches: allMatches.filter { !skipped.contains($0.id) }, style: style)
    }
}
