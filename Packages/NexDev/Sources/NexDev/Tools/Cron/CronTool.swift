import SwiftUI
import NexCore
import NexUI

/// Developer › Cron Explainer.
public enum CronTool {
    public static let id = "developer.cron"
    public static let info = ToolInfo(
        id: id, title: "Cron Explainer",
        subtitle: "Cron expressions in plain words, with the next run times",
        symbol: "calendar.badge.clock", category: .developer,
        keywords: ["cron", "crontab", "schedule", "cron expression", "next run", "every minute", "@daily", "job schedule"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { CronView() } }
}

struct CronView: View {
    @State private var expression = DemoMode.isActive ? "30 7 * * 1-5" : "*/15 * * * *"

    static let examples: [(String, String)] = [
        ("*/5 * * * *", "Every 5 minutes"), ("0 * * * *", "Every hour"), ("0 9 * * 1-5", "Weekdays at 09:00"),
        ("0 0 1 * *", "Monthly"), ("30 2 * * 0", "Sundays at 02:30"), ("0 8,12,18 * * *", "Three times a day"), ("@daily", "Daily at midnight"),
    ]

    var body: some View {
        ToolScreen {
            TextField("Cron expression", text: $expression)
                .font(.title3.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
            HStack(spacing: 0) {
                ForEach(["minute", "hour", "day", "month", "weekday"], id: \.self) { f in
                    Text(f).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            Menu {
                ForEach(Self.examples.indices, id: \.self) { i in Button("\(Self.examples[i].1)  ·  \(Self.examples[i].0)") { expression = Self.examples[i].0 } }
            } label: { Label("Examples", systemImage: "list.bullet") }
        } result: {
            switch Result(catching: { try CronExpression(expression) }) {
            case .failure(let e): ErrorText(e.localizedDescription)
            case .success(let c):
                Text(c.explanation).font(.title3.weight(.semibold))
                let runs = c.nextRuns(after: Date(), count: 5)
                if !runs.isEmpty {
                    Text("Next runs (this device's time zone)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(runs, id: \.self) { d in
                        HStack {
                            Text(d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute()))
                                .monospacedDigit()
                            Spacer()
                            Text(d.formatted(.relative(presentation: .named))).foregroundStyle(.secondary).font(.caption)
                        }
                    }
                } else if !c.reboot {
                    Text("This never runs in the next 5 years.").foregroundStyle(.orange)
                }
                CopyButton(expression, title: "Copy Expression")
            }
        }
    }
}

/// Developer › chmod Calculator.
public enum ChmodTool {
    public static let id = "developer.chmod"
    public static let info = ToolInfo(
        id: id, title: "chmod Calculator",
        subtitle: "File permissions between octal (755) and symbolic (rwxr-xr-x)",
        symbol: "lock.doc", category: .developer,
        keywords: ["chmod", "permissions", "unix", "linux", "octal", "rwx", "755", "644", "file mode", "setuid", "sticky"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { ChmodView() } }
}

struct ChmodView: View {
    @State private var mode = FileMode(bits: 0o755)
    @State private var text = "755"
    @State private var error: String?

    var body: some View {
        ToolScreen {
            TextField("755 or rwxr-xr-x", text: $text)
                .font(.title2.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                .onChange(of: text) {
                    if let m = FileMode(octal: text) ?? FileMode(symbolic: text) { mode = m; error = nil }
                    else if !text.isEmpty { error = "Type 3 or 4 octal digits (755) or 9 letters (rwxr-xr-x)." }
                }
            if let error { ErrorText(error) }
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("")
                    ForEach(["Read", "Write", "Run"], id: \.self) { Text($0).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                }
                ForEach(0..<3, id: \.self) { who in
                    GridRow {
                        Text(["Owner", "Group", "Others"][who]).frame(maxWidth: .infinity, alignment: .leading)
                        ForEach([4, 2, 1], id: \.self) { perm in
                            Toggle("", isOn: Binding(get: { mode.has(who, perm) }, set: { _ in
                                mode.toggle(who, perm); text = mode.octal
                            }))
                            .labelsHidden()
                            .accessibilityLabel("\(["Owner", "Group", "Others"][who]) \(perm == 4 ? "read" : perm == 2 ? "write" : "run")")
                        }
                    }
                }
            }
        } options: {
            Toggle("Set user ID (setuid)", isOn: special(0o4000))
            Toggle("Set group ID (setgid)", isOn: special(0o2000))
            Toggle("Sticky bit", isOn: special(0o1000))
        } result: {
            ValueRow("Octal", mode.octal)
            ValueRow("Symbolic", mode.symbolic)
            ValueRow("Command", "chmod \(mode.octal) file")
            Text(meaning).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func special(_ bit: Int) -> Binding<Bool> {
        Binding(get: { mode.bits & bit != 0 }, set: { on in
            mode = FileMode(bits: on ? mode.bits | bit : mode.bits & ~bit); text = mode.octal
        })
    }

    private var meaning: String {
        switch mode.bits & 0o777 {
        case 0o755: "Typical for programs and folders: everyone can read and run, only the owner can change."
        case 0o644: "Typical for files: everyone can read, only the owner can change."
        case 0o600: "Private file: only the owner can read and change (SSH keys need this)."
        case 0o700: "Private folder or program: only the owner has access."
        case 0o777: "Everyone can read, change and run. Usually a security risk."
        case 0o666: "Everyone can read and change. Usually a security risk."
        default: "Owner \(rwx(6)), group \(rwx(3)), others \(rwx(0))."
        }
    }

    private func rwx(_ shift: Int) -> String {
        let v = (mode.bits >> shift) & 7
        var p: [String] = []
        if v & 4 != 0 { p.append("read") }
        if v & 2 != 0 { p.append("write") }
        if v & 1 != 0 { p.append("run") }
        return p.isEmpty ? "nothing" : p.joined(separator: ", ")
    }
}
