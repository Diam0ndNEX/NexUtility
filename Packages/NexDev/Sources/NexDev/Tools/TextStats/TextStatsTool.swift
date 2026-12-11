import SwiftUI
import NexCore
import NexUI

/// Developer › Text Statistics: counts, reading time, top words and language, live.
public enum TextStatsTool {
    public static let id = "developer.text-stats"
    public static let info = ToolInfo(
        id: id, title: "Text Statistics",
        subtitle: "Characters, words, sentences, lines, reading time, top words and language",
        symbol: "chart.bar.doc.horizontal", category: .developer,
        keywords: ["word count", "character count", "count words", "letters", "reading time", "speaking time",
                   "sentences", "paragraphs", "frequency", "language detect", "bytes"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { TextStatsView() } }
}

struct TextStatsView: View {
    @State private var input = DemoMode.isActive ? "NexUtility bundles the tools of many small apps into one place. It works offline, keeps your files on your device and syncs with iCloud.\n\nEvery tool has history, favorites and Shortcuts actions." : ""
    @State private var stats = TextStats()

    var body: some View {
        ToolScreen {
            TextInputEditor(text: $input, monospaced: false, minHeight: 180)
        } result: {
            if input.isEmpty {
                HintText("Type or paste text to count it.")
            } else {
                StatGrid(items: [
                    ("Characters", "\(stats.characters)"),
                    ("Without spaces", "\(stats.charactersNoSpaces)"),
                    ("Words", "\(stats.words)"),
                    ("Unique words", "\(stats.uniqueWords)"),
                    ("Sentences", "\(stats.sentences)"),
                    ("Paragraphs", "\(stats.paragraphs)"),
                    ("Lines", "\(stats.lines)"),
                    ("Bytes (UTF-8)", "\(stats.bytesUTF8)"),
                    ("Reading time", TextStats.duration(stats.readingSeconds)),
                    ("Speaking time", TextStats.duration(stats.speakingSeconds)),
                ])
                if let lang = stats.language {
                    LabeledContent("Language", value: lang)
                }
                if !stats.topWords.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Most frequent words").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        let maxCount = stats.topWords.first?.count ?? 1
                        ForEach(Array(stats.topWords.enumerated()), id: \.offset) { _, w in
                            HStack {
                                Text(w.word).lineLimit(1).frame(width: 110, alignment: .leading)
                                GeometryReader { g in
                                    Capsule().fill(.tint.opacity(0.6))
                                        .frame(width: max(4, g.size.width * CGFloat(w.count) / CGFloat(maxCount)))
                                }
                                .frame(height: 8)
                                Text("\(w.count)").monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.callout)
                        }
                    }
                }
                CopyButton(summary, title: "Copy Summary")
            }
        }
        .task(id: input) {
            // Debounce a little so very long texts don't recount on every keystroke.
            if input.count > 50_000 { try? await Task.sleep(nanoseconds: 250_000_000) }
            if Task.isCancelled { return }
            let text = input
            stats = await Task.detached(priority: .userInitiated) { TextStats.compute(text) }.value
        }
    }

    private var summary: String {
        """
        Characters: \(stats.characters) (\(stats.charactersNoSpaces) without spaces)
        Words: \(stats.words)
        Sentences: \(stats.sentences)
        Paragraphs: \(stats.paragraphs)
        Lines: \(stats.lines)
        Reading time: \(TextStats.duration(stats.readingSeconds))
        """
    }
}
