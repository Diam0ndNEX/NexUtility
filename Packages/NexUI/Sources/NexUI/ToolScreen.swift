import SwiftUI
import NexCore

/// The standard layout every tool uses: input, options, result, and a Run button.
/// iPhone (compact width): one scrolling column with a sticky Run button at the bottom.
/// iPad with room (detail area at least 1000 pt): input and result side by side, options in a trailing
/// inspector. Narrower iPad layouts (portrait with the sidebar, Split View) use the iPhone column, because
/// there the inspector would float over the input and result.
public struct ToolScreen<Input: View, Options: View, Result: View>: View {
    private let runTitle: String
    private let canRun: Bool
    private let run: (() async -> Void)?
    private let input: Input
    private let options: Options
    private let result: Result
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var running = false
    @State private var showInspector = true
    @State private var optionsExpanded = true

    /// - Parameters:
    ///   - run: nil for live tools that update as you type (no Run button).
    public init(runTitle: String = "Run", canRun: Bool = true, run: (() async -> Void)? = nil,
                @ViewBuilder input: () -> Input, @ViewBuilder options: () -> Options, @ViewBuilder result: () -> Result) {
        self.runTitle = runTitle
        self.canRun = canRun
        self.run = run
        self.input = input()
        self.options = options()
        self.result = result()
    }

    public var body: some View {
        GeometryReader { geo in
            Group {
                if sizeClass == .regular && geo.size.width >= 1000 {
                    wide(sideBySide: geo.size.width - (showInspector && hasOptions ? 320 : 0) >= 700)
                } else {
                    narrow
                }
            }
        }
        .safeAreaInset(edge: .bottom) { runBar }
    }

    private var hasOptions: Bool { Options.self != EmptyView.self }

    /// iPhone: input, options (collapsible, folds after a run so the result is in view), result.
    private var narrow: some View {
        Form {
            Section("Input") { input }
            if Options.self != EmptyView.self {
                Section {
                    DisclosureGroup(isExpanded: $optionsExpanded) { options } label: {
                        Text("Options").font(.subheadline.weight(.semibold))
                    }
                }
            }
            if Result.self != EmptyView.self { Section("Result") { result } }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    /// iPad: options in the inspector; input and result side by side when there's room, else stacked.
    @ViewBuilder private func wide(sideBySide: Bool) -> some View {
        Group {
            if sideBySide {
                HStack(spacing: 0) {
                    Form { Section("Input") { input } }
                    Divider()
                    Form { Section("Result") { result } }
                }
            } else {
                Form {
                    Section("Input") { input }
                    Section("Result") { result }
                }
            }
        }
        .inspector(isPresented: Binding(get: { showInspector && hasOptions }, set: { showInspector = $0 })) {
            Form { Section("Options") { options } }
                .inspectorColumnWidth(min: 260, ideal: 320, max: 420)
        }
        .toolbar {
            if Options.self != EmptyView.self {
                ToolbarItem(placement: .primaryAction) {
                    Button { showInspector.toggle() } label: { Label("Options", systemImage: "sidebar.trailing") }
                }
            }
        }
    }

    @ViewBuilder private var runBar: some View {
        if let run {
            Button {
                guard !running else { return }
                running = true
                Task {
                    await run()
                    running = false
                    withAnimation { optionsExpanded = false }
                }
            } label: {
                HStack {
                    if running { ProgressView().tint(.white) }
                    Text(running ? "Working…" : runTitle).fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canRun || running)
            .keyboardShortcut(.return, modifiers: .command)
            .padding(.horizontal)
            .padding(.bottom, 8)
            .background(.bar)
        }
    }
}

public extension ToolScreen where Options == EmptyView {
    init(runTitle: String = "Run", canRun: Bool = true, run: (() async -> Void)? = nil,
         @ViewBuilder input: () -> Input, @ViewBuilder result: () -> Result) {
        self.init(runTitle: runTitle, canRun: canRun, run: run, input: input, options: { EmptyView() }, result: result)
    }
}
